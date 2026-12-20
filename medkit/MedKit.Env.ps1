# Digital Nerve Med Kit - device requirements scan.
# READ ONLY. Nothing here installs, changes or writes to the machine.
# Every item carries: what was found, whether it is enough, and which button
# would fix it. A check that cannot be done says "unknown" and never counts
# as a pass.

function Get-OsInfo {
    $o = [ordered]@{ Caption = ''; Version = ''; Build = ''; Unknown = $true }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $o.Caption = [string]$os.Caption
        $o.Version = [string]$os.Version
        $o.Build = [string]$os.BuildNumber
        $o.Unknown = $false
    } catch { }
    return [pscustomobject]$o
}

function Get-NetFxVersions {
    <# Reads the .NET Framework versions Windows actually registers. #>
    $found = New-Object System.Collections.ArrayList
    $root = 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP'
    if (-not (Test-Path $root)) { return $found }
    foreach ($v in @('v2.0.50727', 'v3.0', 'v3.5', 'v4')) {
        $key = Join-Path $root $v
        if (-not (Test-Path $key)) { continue }
        $p = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        $ver = ''
        if ($p.PSObject.Properties.Name -contains 'Version') { $ver = [string]$p.Version }
        $installed = $true
        if ($p.PSObject.Properties.Name -contains 'Install') { $installed = ([int]$p.Install -eq 1) }
        if ($v -eq 'v4' -and ($p.PSObject.Properties.Name -contains 'Release')) {
            $rel = [int]$p.Release
            $ver = switch ($rel) {
                { $_ -ge 533320 } { '4.8.1'; break }
                { $_ -ge 528040 } { '4.8'; break }
                { $_ -ge 461808 } { '4.7.2'; break }
                { $_ -ge 460798 } { '4.7'; break }
                { $_ -ge 394802 } { '4.6.2'; break }
                default { "release $rel" }
            }
        }
        if ($installed) { [void]$found.Add([pscustomobject]@{ Name = $v; Version = $ver }) }
    }
    return $found
}

function Get-VcRedistributables {
    <# Visual C++ runtimes, from the uninstall registry (both views). #>
    $found = New-Object System.Collections.ArrayList
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        if (-not (Test-Path $root)) { continue }
        foreach ($k in Get-ChildItem -Path $root -ErrorAction SilentlyContinue) {
            $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p -or -not $p.DisplayName) { continue }
            if ($p.DisplayName -match 'Visual C\+\+ (\d{4}) Redistributable') {
                $found.Add([pscustomobject]@{ Name = [string]$p.DisplayName; Version = [string]$p.DisplayVersion }) | Out-Null
            }
        }
    }
    return ($found | Sort-Object Name -Unique)
}

function Get-DiskSpace {
    param([string]$Path)
    $r = [ordered]@{ Drive = ''; FreeGB = 0; TotalGB = 0; Unknown = $true }
    try {
        if ([string]::IsNullOrWhiteSpace($Path)) { $Path = (Get-Location).Path }
        $root = [System.IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $Path).Path)
        $d = New-Object System.IO.DriveInfo($root)
        $r.Drive = $root
        $r.FreeGB = [math]::Round($d.AvailableFreeSpace / 1GB, 1)
        $r.TotalGB = [math]::Round($d.TotalSize / 1GB, 1)
        $r.Unknown = $false
    } catch { }
    return [pscustomobject]$r
}

function Get-SqlReadiness {
    <#
      Which SQL Server instances exist, and which of them can restore the
      original backup. A backup can never be restored by an engine older than
      the one that wrote it, and it also cannot be restored by a much newer one:
      database version 539 (SQL Server 2000) tops out at SQL Server 2008 R2.
    #>
    param([int]$BackupDatabaseVersion = 539)
    $maxEngine = switch ($BackupDatabaseVersion) {
        { $_ -le 539 } { '10.50' }   # SQL Server 2000 backup -> 2008 R2 is the ceiling
        { $_ -le 655 } { '11.0' }    # SQL Server 2005 backup -> 2012 is the ceiling
        default { '' }               # unknown; do not guess
    }
    $rows = New-Object System.Collections.ArrayList
    foreach ($i in (Get-SqlInstances)) {
        $major = ''
        if ($i.Version) { $major = ($i.Version -split '\.')[0..1] -join '.' }
        $can = 'unknown'
        if ($major) {
            $can = $(if ($maxEngine -and ([double]$major -le [double]$maxEngine)) { 'yes' } else { 'no' })
        }
        $rows.Add([pscustomobject]@{
            Instance = $i.Instance; DataSource = $i.DataSource; Version = $i.Version
            Edition = $i.Edition; State = $i.State; CanRestoreOriginal = $can
        }) | Out-Null
    }
    return [pscustomobject]@{ Instances = @($rows); Ceiling = $maxEngine; BackupVersion = $BackupDatabaseVersion }
}

function Get-DeviceRequirements {
    <#
      One read-only pass over the machine. Returns the items, a one-line
      verdict in Arabic for the window, and the same verdict in English for
      the console (the console stays English so it can never show mojibake).
    #>
    param([string]$AppRoot)

    $items = New-Object System.Collections.ArrayList
    $os = Get-OsInfo
    $isWin = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) { $isWin = $IsWindows }

    # Windows
    $osStatus = 'unknown'; $osDetail = 'مقدرتش أقرا نسخة ويندوز'
    if (-not $os.Unknown) {
        $osStatus = 'ok'
        $osDetail = "$($os.Caption) — إصدار $($os.Version) (build $($os.Build))"
        if ($os.Version -like '6.1.*') { $osDetail += ' · ويندوز ٧: .NET 3.5 موجود فيه أصلاً' }
    }
    $items.Add([pscustomobject]@{
        Key = 'windows'; Name = 'ويندوز'; Status = $osStatus; Version = $os.Version
        Detail = $osDetail; Fix = ''
    }) | Out-Null

    # SQL Server
    $sql = Get-SqlReadiness
    $sqlStatus = 'missing'; $sqlDetail = 'مفيش أي SQL Server على الجهاز'
    if ($sql.Instances.Count -gt 0) {
        $sqlStatus = 'ok'
        $parts = @()
        foreach ($i in $sql.Instances) {
            $can = switch ($i.CanRestoreOriginal) { 'yes' { 'يفتح النسخة الأصلية' } 'no' { 'مش هيفتح النسخة الأصلية' } default { 'مش متأكد' } }
            $parts += ("{0} ({1}) — {2}" -f $i.DataSource, $i.Version, $can)
        }
        $sqlDetail = $parts -join ' · '
        if (-not ($sql.Instances | Where-Object { $_.CanRestoreOriginal -eq 'yes' })) { $sqlStatus = 'old' }
    }
    $items.Add([pscustomobject]@{
        Key = 'sql'; Name = 'SQL Server'; Status = $sqlStatus; Version = ($sql.Instances | ForEach-Object { $_.Version } | Select-Object -First 1)
        Detail = $sqlDetail; Fix = $(if ($sqlStatus -eq 'missing' -or $sqlStatus -eq 'old') { 'sql-install' } else { '' })
    }) | Out-Null

    # .NET Framework
    $fx = @(Get-NetFxVersions)
    $has35 = [bool]($fx | Where-Object { $_.Name -eq 'v3.5' })
    $fxStatus = 'unknown'; $fxDetail = 'مقدرتش أقرا نسخ .NET'
    if ($fx.Count -gt 0) {
        $fxStatus = $(if ($has35) { 'ok' } else { 'missing' })
        $fxDetail = ($fx | ForEach-Object { "$($_.Name) $($_.Version)".Trim() }) -join ' · '
        if (-not $has35) { $fxDetail += ' — 3.5 ناقص (محتاجينه لتسطيب 2008 R2 بس)' }
    }
    $items.Add([pscustomobject]@{
        Key = 'netfx'; Name = '.NET Framework'; Status = $fxStatus; Version = (($fx | ForEach-Object { $_.Version }) -join ', ')
        Detail = $fxDetail; Fix = $(if ($fxStatus -eq 'missing') { 'netfx35' } else { '' })
    }) | Out-Null

    # PowerShell
    $psStatus = 'ok'; $psDetail = "PowerShell $($PSVersionTable.PSVersion)"
    if ($PSVersionTable.PSVersion.Major -lt 5) { $psStatus = 'old'; $psDetail += ' — أقدم من 5.1، بعض الأوامر هتشتغل بتحفظ' }
    $items.Add([pscustomobject]@{
        Key = 'powershell'; Name = 'PowerShell'; Status = $psStatus; Version = [string]$PSVersionTable.PSVersion
        Detail = $psDetail; Fix = ''
    }) | Out-Null

    # VC++ runtimes
    $vc = @(Get-VcRedistributables)
    $items.Add([pscustomobject]@{
        Key = 'vcpp'; Name = 'Visual C++'; Status = $(if ($vc.Count -gt 0) { 'ok' } else { 'unknown' })
        Version = (($vc | ForEach-Object { $_.Name }) -join ' · ')
        Detail = $(if ($vc.Count -gt 0) { "$($vc.Count) نسخة مسطّبة" } else { 'مفيش نسخة مسجّلة — بعض أدوات SQL بتحتاجها' })
        Fix = ''
    }) | Out-Null

    # Disk
    $disk = Get-DiskSpace -Path $AppRoot
    $diskStatus = 'unknown'; $diskDetail = 'مقدرتش أقرا المساحة'
    if (-not $disk.Unknown) {
        $diskStatus = $(if ($disk.FreeGB -ge 3) { 'ok' } else { 'old' })
        # Drive letter goes at the end of the Arabic sentence, without a trailing
        # backslash: a neutral "D:\" run at the edge of an RTL line jumps to the
        # other side and the free-space figure gets hard to read.
        $drv = ([string]$disk.Drive) -replace '\\+$', ''
        $diskDetail = ("فاضي {1} جيجا من {2} جيجا على {0}" -f $drv, $disk.FreeGB, $disk.TotalGB)
        if ($disk.FreeGB -lt 3) { $diskDetail += ' — 2008 R2 محتاج 2.2 جيجا على الأقل' }
    }
    $items.Add([pscustomobject]@{
        Key = 'disk'; Name = 'المساحة'; Status = $diskStatus; Version = [string]$disk.FreeGB
        Detail = $diskDetail; Fix = ''
    }) | Out-Null

    # installer present?
    $inst = Find-SqlInstaller -Root $AppRoot
    $items.Add([pscustomobject]@{
        Key = 'installer'; Name = 'ملف تسطيب SQL Server'; Status = $(if ($inst.Found) { 'ok' } else { 'missing' })
        Version = ''
        Detail = $(if ($inst.Found) { $inst.Path } else { 'مش موجود في فولدر البرنامج' })
        Fix = $(if ($inst.Found) { '' } else { 'download' })
    }) | Out-Null

    # verdict
    $missing = @($items | Where-Object { $_.Status -eq 'missing' })
    $old = @($items | Where-Object { $_.Status -eq 'old' })
    $unknown = @($items | Where-Object { $_.Status -eq 'unknown' })
    $sqlItem = $items | Where-Object { $_.Key -eq 'sql' }
    $verdictAr = ''
    $verdictEn = ''
    if ($sqlItem.Status -eq 'missing') {
        $verdictAr = 'الجهاز ناقصه SQL Server'
        $verdictEn = 'Verdict: SQL Server is missing.'
    } elseif ($sqlItem.Status -eq 'old') {
        $verdictAr = 'الجهاز فيه SQL حديث، والنسخة الأصلية محتاجة تحويل مرة واحدة'
        $verdictEn = 'Verdict: SQL Server present but cannot restore the original backup; a one-time conversion is needed.'
    } elseif ($missing.Count -gt 0 -or $old.Count -gt 0) {
        $names = (@($missing + $old) | ForEach-Object { $_.Name }) -join '، '
        $verdictAr = "الجهاز ناقصه: $names"
        $verdictEn = 'Verdict: missing or too old: ' + ((@($missing + $old) | ForEach-Object { $_.Name }) -join ', ')
    } elseif ($unknown.Count -gt 0) {
        $names = ($unknown | ForEach-Object { $_.Name }) -join '، '
        $verdictAr = "مش متأكد من: $names — محتاج فحص تاني"
        $verdictEn = 'Verdict: could not check: ' + (($unknown | ForEach-Object { $_.Name }) -join ', ')
    } else {
        $verdictAr = 'الجهاز جاهز'
        $verdictEn = 'Verdict: the machine is ready.'
    }

    return [pscustomobject]@{
        Items = @($items); VerdictAr = $verdictAr; VerdictEn = $verdictEn
        Os = $os; Sql = $sql; NetFx = $fx; Disk = $disk
        Missing = $missing; TooOld = $old; Unknown = $unknown
        ReadOnly = $true
    }
}

function Format-DeviceRequirements {
    <# Console rendering. English only, so a plain cmd window never shows mojibake. #>
    param([pscustomobject]$Report)
    $english = @{
        windows = 'Windows'; sql = 'SQL Server'; netfx = '.NET Framework'
        powershell = 'PowerShell'; vcpp = 'Visual C++'; disk = 'Disk space'
        installer = 'SQL Server installer'
    }
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('Device requirements (read only)')
    foreach ($i in $Report.Items) {
        $mark = switch ($i.Status) { 'ok' { 'OK     ' } 'missing' { 'MISSING' } 'old' { 'TOO OLD' } default { 'UNKNOWN' } }
        $ver = if ($i.Version) { " [$($i.Version)]" } else { '' }
        $nm = $i.Name
        if ($english.ContainsKey($i.Key)) { $nm = $english[$i.Key] }
        [void]$lines.Add(("  {0} {1}{2}" -f $mark, $nm, $ver))
    }
    [void]$lines.Add('  ' + $Report.VerdictEn)
    return ($lines -join [Environment]::NewLine)
}
