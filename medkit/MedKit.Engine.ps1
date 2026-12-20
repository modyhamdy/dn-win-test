# Digital Nerve Med Kit - SQL engine layer.
#
# Three questions, answered before any file is touched:
#   1. Which SQL engines are on this machine?  (service instances AND LocalDB)
#   2. Which one is this tool allowed to use?  (the one where we are sysadmin)
#   3. What does the user read when the answer is "none"?
#
# Rules this file follows:
#   - Never assume ".\SQLEXPRESS". Ask the machine.
#   - Never guess an instance name that is not registered.
#   - A permission we could not verify is "unknown", never "yes".
#   - Arabic for the user, English for the console (the console can be a code page 437 window).
#
# Windows only for the probing paths; every function returns a plain object so the
# decision logic can be unit-tested without SQL Server (see MedKit.SelfTest.ps1).

$script:LocalDbSearchRoots = @(
    'C:\Program Files\Microsoft SQL Server',
    'C:\Program Files (x86)\Microsoft SQL Server'
)

function Get-SqlcmdInfo {
    <#
      Where is sqlcmd, if it is anywhere. Windows installs it in a versioned
      folder, so PATH alone is not enough. This is a pre-flight report only:
      the export path talks to SQL Server through .NET, not through sqlcmd.
    #>
    param([string]$AppRoot)
    $r = [ordered]@{ Found = $false; Path = ''; Version = ''; Source = ''; Searched = @() }
    $tried = New-Object System.Collections.ArrayList

    try {
        $c = Get-Command 'sqlcmd.exe' -ErrorAction SilentlyContinue
        if ($c) {
            $r.Found = $true; $r.Path = [string]$c.Source; $r.Source = 'PATH'
        }
    } catch { }

    $onWindows = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) { $onWindows = $IsWindows }
    if (-not $r.Found -and $onWindows) {
        $dirs = New-Object System.Collections.ArrayList
        if ($AppRoot) { [void]$dirs.Add($AppRoot) }
        foreach ($root in @('C:\Program Files\Microsoft SQL Server', 'C:\Program Files (x86)\Microsoft SQL Server')) {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            try {
                Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
                    ForEach-Object { [void]$dirs.Add((Join-Path $_.FullName 'Tools\Binn')) }
            } catch { }
        }
        [void]$dirs.Add('C:\Program Files\Microsoft SQL Server\Client SDK\ODBC\170\Tools\Binn')
        [void]$dirs.Add('C:\Program Files\Microsoft SQL Server\Client SDK\ODBC\180\Tools\Binn')
        foreach ($d in $dirs) {
            if ([string]::IsNullOrWhiteSpace($d)) { continue }
            [void]$tried.Add($d)
            try {
                $p = Join-Path $d 'sqlcmd.exe'
                if (Test-Path -LiteralPath $p -PathType Leaf) {
                    $r.Found = $true; $r.Path = $p; $r.Source = 'install folder'
                    break
                }
            } catch { }
        }
    }
    $r.Searched = @($tried)
    if ($r.Found) {
        try {
            $v = & $r.Path -? 2>&1 | Select-Object -First 1
            $r.Version = ([string]$v).Trim()
        } catch { }
        try {
            if (-not $r.Version) {
                $fi = Get-Item -LiteralPath $r.Path
                $r.Version = $fi.VersionInfo.FileVersion
            }
        } catch { }
    }
    return [pscustomobject]$r
}

function Get-LocalDbInfo {
    <#
      LocalDB instances are per user and have no service: the only way to see
      them is sqllocaldb.exe. A machine can have the LocalDB runtime with no
      instance created yet, which is not the same thing as "no engine".
    #>
    param([string]$AppRoot)
    $r = [ordered]@{
        ToolFound = $false; ToolPath = ''; Instances = @()
        RuntimePresent = $false; Note = ''
    }
    $exe = ''
    try {
        $c = Get-Command 'sqllocaldb.exe' -ErrorAction SilentlyContinue
        if ($c) { $exe = [string]$c.Source }
    } catch { }
    $onWindows = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) { $onWindows = $IsWindows }
    if (-not $exe -and $onWindows) {
        $cands = New-Object System.Collections.ArrayList
        foreach ($root in $script:LocalDbSearchRoots) {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            try {
                Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
                    ForEach-Object { [void]$cands.Add((Join-Path $_.FullName 'Tools\Binn\SqlLocalDB.exe')) }
            } catch { }
        }
        if ($AppRoot) {
            try { [void]$cands.Add((Join-Path $AppRoot 'SqlLocalDB.exe')) } catch { }
        }
        foreach ($p in $cands) {
            if (Test-Path -LiteralPath $p -PathType Leaf) { $exe = $p; break }
        }
    }
    if (-not $exe) {
        $r.Note = 'sqllocaldb.exe not found: LocalDB is not installed on this machine.'
        return [pscustomobject]$r
    }
    $r.ToolFound = $true; $r.ToolPath = $exe; $r.RuntimePresent = $true

    $names = @()
    try { $names = @(& $exe info 2>$null) } catch { $names = @() }
    $list = New-Object System.Collections.ArrayList
    foreach ($n in $names) {
        $name = ([string]$n).Trim()
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        if ($name -match '^(?i)(sql server|microsoft|\(c\))') { continue }
        $detail = @()
        try { $detail = @(& $exe info $name 2>$null) } catch { }
        $version = ''; $state = ''
        foreach ($line in $detail) {
            $t = ([string]$line).Trim()
            if ($t -match '^Version:\s*(.+)$') { $version = $Matches[1].Trim() }
            if ($t -match '^State:\s*(.+)$') { $state = $Matches[1].Trim() }
        }
        [void]$list.Add([pscustomobject]@{
            Name = $name; Version = $version; State = $state
            DataSource = "(localdb)\$name"
        })
    }
    $r.Instances = @($list)
    if ($list.Count -eq 0) { $r.Note = 'LocalDB runtime is installed but no instance exists yet.' }
    return [pscustomobject]$r
}

function Get-SqlEngineInventory {
    <#
      Every engine this tool could use, service instances first, LocalDB after.
      Registry-based discovery comes from Get-SqlInstances (MedKit.Sql.ps1) and
      covers the default instance and every named one, whatever it is called.
    #>
    param([string]$AppRoot)
    $rows = New-Object System.Collections.ArrayList
    $isWin = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) { $isWin = $IsWindows }
    if (-not $isWin) {
        return [pscustomobject]@{ Engines = @(); LocalDb = $null; Sqlcmd = $null; Windows = $false }
    }

    try {
        foreach ($i in @(Get-SqlInstances)) {
            $running = ($i.State -eq 'Running')
            [void]$rows.Add([pscustomobject]@{
                Kind = 'service'; Name = $i.Instance; DataSource = $i.DataSource
                Version = [string]$i.Version; Edition = [string]$i.Edition
                State = [string]$i.State; Running = $running
                Service = [string]$i.Service; InstanceId = [string]$i.InstanceId
            })
        }
    } catch { }

    $ldb = Get-LocalDbInfo -AppRoot $AppRoot
    foreach ($l in $ldb.Instances) {
        [void]$rows.Add([pscustomobject]@{
            Kind = 'localdb'; Name = $l.Name; DataSource = $l.DataSource
            Version = [string]$l.Version; Edition = 'LocalDB'
            State = [string]$l.State; Running = ($l.State -match '(?i)running')
            Service = ''; InstanceId = ''
        })
    }

    $sqlcmd = Get-SqlcmdInfo -AppRoot $AppRoot
    return [pscustomobject]@{
        Engines = @($rows); LocalDb = $ldb; Sqlcmd = $sqlcmd; Windows = $true
    }
}

function Test-SqlEngineAccess {
    <#
      Can this tool actually do the job on that engine? Restoring needs
      CREATE DATABASE (dbcreator) and reading every table needs to be able to
      get in at all. sysadmin is the clean answer; anything less is reported,
      never assumed.
    #>
    param(
        [Parameter(Mandatory)][pscustomobject]$Engine,
        [string]$User,
        [string]$Password,
        [int]$TimeoutSeconds = 15
    )
    $r = [ordered]@{
        Engine = $Engine.DataSource; Connected = $false
        Access = 'none'            # sysadmin | control | dbcreator | none | no-login | unreachable
        Login = ''; Version = ''; Edition = ''; Reason = ''; Number = 0
        IsSysadmin = $false; CanCreateDatabase = $false
    }
    $prov = $null
    try {
        $prov = New-SqlProvider -DataSource $Engine.DataSource -Database 'master' -User $User -Password $Password -WindowsAuth:(-not $User)
    } catch {
        $e = Get-SqlErrorInfo -ErrorRecord $_
        $r.Number = [int]$e.Number
        $r.Reason = [string]$e.Message
        if ($e.Number -eq 18456) { $r.Access = 'no-login' }
        else { $r.Access = 'unreachable' }
        return [pscustomobject]$r
    }
    $r.Connected = $true
    try {
        $q = @"
SELECT
  SUSER_SNAME() AS login_name,
  CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(64)) AS version,
  CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS edition,
  IS_SRVROLEMEMBER('sysadmin') AS is_sysadmin,
  IS_SRVROLEMEMBER('dbcreator') AS is_dbcreator,
  HAS_PERMS_BY_NAME(NULL, NULL, 'CONTROL SERVER') AS can_control
"@
        $row = (Invoke-SqlReader -Provider $prov -Query $q -Timeout $TimeoutSeconds).Rows[0]
        $r.Login = [string]$row[0]
        $r.Version = [string]$row[1]
        $r.Edition = [string]$row[2]
        $r.IsSysadmin = ([int]$row[3] -eq 1)
        $isDbCreator = ([int]$row[4] -eq 1)
        $canControl = ([int]$row[5] -eq 1)
        $r.CanCreateDatabase = ($r.IsSysadmin -or $isDbCreator -or $canControl)
        if ($r.IsSysadmin) { $r.Access = 'sysadmin' }
        elseif ($canControl) { $r.Access = 'control' }
        elseif ($isDbCreator) { $r.Access = 'dbcreator' }
        else { $r.Access = 'none' }
    } catch {
        $e = Get-SqlErrorInfo -ErrorRecord $_
        $r.Number = [int]$e.Number
        $r.Reason = [string]$e.Message
        $r.Access = 'none'
    }
    return [pscustomobject]$r
}

function Get-EngineRank {
    param([pscustomobject]$Candidate)
    # Lower is better. sysadmin beats every other permission; a running engine
    # beats a stopped one; then the newest version, because a newer engine can
    # restore an older backup and not the other way round.
    $accessRank = switch ($Candidate.Access) {
        'sysadmin' { 0 } 'control' { 1 } 'dbcreator' { 2 } 'none' { 3 }
        'no-login' { 4 } default { 5 }
    }
    # Mody's rule (Dec 20): use the SQL Server that is already on the machine.
    # A service instance is that engine; LocalDB is the fallback when there is none.
    $kindRank = 0
    if ($Candidate.Engine.Kind -eq 'localdb') { $kindRank = 1 }
    $runRank = 0
    if (-not $Candidate.Engine.Running) { $runRank = 1 }
    $verRank = 0
    try {
        $v = [string]$Candidate.Version
        if ($v) {
            $parts = $v.Split('.')
            if ($parts.Count -ge 2) { $verRank = -(1000 * [int]$parts[0] + [int]$parts[1]) }
        }
    } catch { }
    return ($accessRank * 10000000) + ($kindRank * 1000000) + ($runRank * 100000) + $verRank
}

function Select-MedKitEngine {
    <#
      The decision the whole tool hangs on. Returns the engine to use, or a
      reason in Arabic that the window can show as-is. -Inventory exists so the
      "no engine at all" path can be tested on a machine that has one.
    #>
    param(
        [object[]]$Inventory,
        [string]$Prefer,
        [string]$User,
        [string]$Password,
        [string]$AppRoot
    )
    $inv = $null
    if ($null -eq $Inventory) { $inv = Get-SqlEngineInventory -AppRoot $AppRoot }
    else {
        $inv = [pscustomobject]@{
            Engines = @($Inventory)
            LocalDb = (Get-LocalDbInfo -AppRoot $AppRoot)
            Sqlcmd = (Get-SqlcmdInfo -AppRoot $AppRoot)
            Windows = $true
        }
    }

    $result = [ordered]@{
        Ok = $false; Chosen = $null; Candidates = @(); MessageAr = ''; MessageEn = ''
        Sqlcmd = $inv.Sqlcmd; LocalDb = $inv.LocalDb; Inventory = @($inv.Engines)
        Preflight = @()
    }

    if (@($inv.Engines).Count -eq 0) {
        $result.MessageAr = Get-SqlMissingMessageAr -Inventory $inv
        $result.MessageEn = 'No SQL Server instance and no LocalDB instance was found on this machine.'
        return [pscustomobject]$result
    }

    $probed = New-Object System.Collections.ArrayList
    foreach ($e in @($inv.Engines)) {
        # A stopped service instance cannot answer a permission question. Start it
        # once (this tool already runs as administrator) and say so, instead of
        # reporting "no permission" for an engine that simply was not running.
        if ($e.Kind -eq 'service' -and -not $e.Running -and $e.Service) {
            try {
                Start-Service -Name $e.Service -ErrorAction Stop
                Start-Sleep -Seconds 2
                $svc = Get-Service -Name $e.Service -ErrorAction SilentlyContinue
                if ($svc -and $svc.Status -eq 'Running') {
                    $e.Running = $true; $e.State = 'Running'
                    [void]$result.Preflight.Add("Started the stopped SQL Server service $($e.Service) to check it.")
                }
            } catch {
                [void]$result.Preflight.Add("Could not start $($e.Service): $($_.Exception.Message)")
            }
        }
        $access = Test-SqlEngineAccess -Engine $e -User $User -Password $Password
        $cand = [pscustomobject]@{
            Engine = $e; Access = $access.Access; IsSysadmin = $access.IsSysadmin
            CanCreateDatabase = $access.CanCreateDatabase; Login = $access.Login
            Version = $(if ($access.Version) { $access.Version } else { $e.Version })
            Edition = $(if ($access.Edition) { $access.Edition } else { $e.Edition })
            Reason = $access.Reason; Number = $access.Number
        }
        [void]$probed.Add($cand)
    }
    $result.Candidates = @($probed)

    $usable = @($probed | Where-Object { $_.CanCreateDatabase })
    if ($Prefer) {
        $hit = $probed | Where-Object {
            $_.Engine.DataSource -eq $Prefer -or $_.Engine.Name -eq $Prefer -or
            ($_.Engine.DataSource -eq ".\$Prefer") -or ($_.Engine.DataSource -eq "(localdb)\$Prefer")
        } | Select-Object -First 1
        if (-not $hit) {
            $result.MessageAr = "الإنستانس اللي اتحدد ($Prefer) مش موجود على الجهاز. الموجود: " +
                ((@($probed | ForEach-Object { $_.Engine.DataSource }) ) -join ' · ')
            $result.MessageEn = "The requested instance '$Prefer' is not on this machine."
            return [pscustomobject]$result
        }
        if (-not $hit.CanCreateDatabase) {
            $result.MessageAr = "الإنستانس $($hit.Engine.DataSource) موجود بس مش معانا عليه صلاحية إنشاء قاعدة. " + (Get-AccessExplainAr -Candidate $hit)
            $result.MessageEn = "Instance '$($hit.Engine.DataSource)' is present but this login cannot create a database there."
            return [pscustomobject]$result
        }
        $result.Ok = $true
        $result.Chosen = $hit
        $result.MessageAr = "هيستخدم $($hit.Engine.DataSource) ($($hit.Version))."
        $result.MessageEn = "Using $($hit.Engine.DataSource)."
        return [pscustomobject]$result
    }

    if ($usable.Count -eq 0) {
        $why = (@($probed | ForEach-Object { "$($_.Engine.DataSource): $(Get-AccessExplainAr -Candidate $_)" })) -join ' · '
        $result.MessageAr = 'فيه SQL Server على الجهاز، بس مفيش إنستانس منه معانا عليه صلاحية sysadmin أو dbcreator، فمش هنقدر نعمل قاعدة مؤقتة. ' + $why +
            ' الحل: شغّل الميديكال كيت بحساب ويندوز مدير، أو ادي الحساب اللي بتشتغل بيه صلاحية sysadmin على الإنستانس.'
        $result.MessageEn = 'SQL Server is installed but no instance grants this login sysadmin or dbcreator.'
        return [pscustomobject]$result
    }

    $best = $usable | Sort-Object -Property @{ Expression = { Get-EngineRank -Candidate $_ } } | Select-Object -First 1
    $result.Ok = $true
    $result.Chosen = $best
    $result.MessageAr = "هيستخدم $($best.Engine.DataSource) ($($best.Version)) — الصلاحية: $($best.Access)."
    $result.MessageEn = "Using $($best.Engine.DataSource) ($($best.Version)), access $($best.Access)."
    return [pscustomobject]$result
}

function Get-AccessExplainAr {
    param([pscustomobject]$Candidate)
    switch ($Candidate.Access) {
        'sysadmin' { return 'sysadmin' }
        'control' { return 'CONTROL SERVER (مش sysadmin بالاسم، بس يقدر)' }
        'dbcreator' { return 'dbcreator (يقدر يعمل قاعدة، مش مضمون يقرا كل الجداول)' }
        'no-login' { return "الدخول مرفوض (خطأ $($Candidate.Number))" }
        'unreachable' { return "مش عارف أوصل (خطأ $($Candidate.Number))" }
        default { return 'مفيش صلاحية إنشاء قاعدة' }
    }
}

function Get-SqlMissingMessageAr {
    <#
      The sentence Mody reads when the machine really has no engine. It has to
      say what is missing, what to do, and that nothing was changed.
    #>
    param($Inventory)
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('مفيش SQL Server على الجهاز ده، فمش هنقدر نفتح نسخة بي-كونكت.')
    [void]$lines.Add('')
    [void]$lines.Add('الملف اللي اختارته ما اتفتحش ولا اتعدل، والجهاز ما اتغيرش فيه أي حاجة.')
    [void]$lines.Add('')
    if ($Inventory -and $Inventory.LocalDb -and $Inventory.LocalDb.RuntimePresent) {
        [void]$lines.Add('عندك LocalDB متسطب بس مفيش إنستانس متعمل عليه. افتح Command Prompt واكتب:')
        [void]$lines.Add('    sqllocaldb create DNMEDKIT')
        [void]$lines.Add('وبعدين شغّل الميديكال كيت تاني — هيلاقيه لوحده.')
    } else {
        [void]$lines.Add('عندك اختيارين:')
        [void]$lines.Add('١) تسطّب SQL Server Express مرة واحدة (مجاني) من مايكروسوفت، وبعد كده الميديكال كيت هيلاقيه لوحده في كل مرة.')
        [void]$lines.Add('٢) تسطّب SQL Server 2008 R2 Express اللي مع البرنامج لو الجهاز قديم وبي-كونكت عليه 2008.')
        [void]$lines.Add('')
        [void]$lines.Add('لو النسخة اللي عندك على جهاز تاني (زي اللاب بتاعك)، افتح النسخة من الجهاز اللي عليه SQL Server.')
    }
    return ($lines -join [Environment]::NewLine)
}

function Format-EnginePreflight {
    <#
      The one-screen answer before any work starts. Arabic for the window,
      English for a console that cannot show Arabic.
    #>
    param([pscustomobject]$Selection)
    $ar = New-Object System.Collections.ArrayList
    $en = New-Object System.Collections.ArrayList
    [void]$ar.Add('فحص SQL Server قبل ما نبدأ:')
    if ($Selection.Inventory -and @($Selection.Inventory).Count -gt 0) {
        foreach ($e in @($Selection.Inventory)) {
            $kindAr = if ($e.Kind -eq 'localdb') { 'LocalDB' } else { 'خدمة' }
            [void]$ar.Add("  - $($e.DataSource) · $kindAr · إصدار $($e.Version) · $($e.State)")
            [void]$en.Add("  - $($e.DataSource) [$($e.Kind)] version $($e.Version) state $($e.State)")
        }
    } else {
        [void]$ar.Add('  - مفيش أي إنستانس')
        [void]$en.Add('  - none')
    }
    if ($Selection.Sqlcmd) {
        if ($Selection.Sqlcmd.Found) {
            [void]$ar.Add("  - sqlcmd: موجود ($($Selection.Sqlcmd.Path))")
            [void]$en.Add("  - sqlcmd: found at $($Selection.Sqlcmd.Path)")
        } else {
            [void]$ar.Add('  - sqlcmd: مش موجود — التصدير مش محتاجه (الأداة بتتكلم مع SQL Server مباشرة)، بس أي إصلاح يدوي بالـsqlcmd هيتأجل لحد ما يتسطب.')
            [void]$en.Add('  - sqlcmd: not found (the export path does not need it)')
        }
    }
    if ($Selection.Ok) {
        [void]$ar.Add("  - القرار: $($Selection.MessageAr)")
        [void]$en.Add("  - decision: $($Selection.MessageEn)")
    } else {
        [void]$ar.Add('  - القرار: مفيش محرك ينفع')
        [void]$en.Add('  - decision: no usable engine')
    }
    return [pscustomobject]@{
        Arabic = ($ar -join [Environment]::NewLine)
        English = ($en -join [Environment]::NewLine)
        Lines = @($en)
    }
}
