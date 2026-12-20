# Digital Nerve Med Kit - SQL Server layer (discovery, restore, export)
# Windows only for the real path; the simulation provider has no dependencies.

function Get-SqlInstances {
    $found = New-Object System.Collections.ArrayList
    $isWin = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) { $isWin = $IsWindows }
    if (-not $isWin) { return $found }

    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SQL Server\Instance Names\SQL'
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $props = Get-ItemProperty -Path $root -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        foreach ($p in $props.PSObject.Properties) {
            if ($p.Name -like 'PS*') { continue }
            $instanceName = $p.Name
            $instanceId = [string]$p.Value
            $version = ''
            $edition = ''
            $setup = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$instanceId\Setup"
            if (Test-Path $setup) {
                $s = Get-ItemProperty -Path $setup -ErrorAction SilentlyContinue
                if ($s) {
                    if ($s.PSObject.Properties.Name -contains 'Version') { $version = [string]$s.Version }
                    if ($s.PSObject.Properties.Name -contains 'Edition') { $edition = [string]$s.Edition }
                }
            }
            $dataSource = if ($instanceName -eq 'MSSQLSERVER') { '.' } else { ".\$instanceName" }
            $serviceName = if ($instanceName -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { "MSSQL`$$instanceName" }
            $state = 'unknown'
            try {
                $svc = Get-Service -Name $serviceName -ErrorAction Stop
                $state = [string]$svc.Status
            } catch { }
            [void]$found.Add([pscustomobject]@{
                Instance = $instanceName; DataSource = $dataSource; InstanceId = $instanceId
                Version = $version; Edition = $edition; Service = $serviceName; State = $state
            })
        }
    }
    return $found
}

function Start-SqlInstance {
    param([pscustomobject]$Instance)
    if ($Instance.State -eq 'Running') { return $true }
    try {
        Start-Service -Name $Instance.Service -ErrorAction Stop
        Start-Sleep -Seconds 3
        return ((Get-Service -Name $Instance.Service).Status -eq 'Running')
    } catch { return $false }
}

function New-SqlProvider {
    param(
        [Parameter(Mandatory)][string]$DataSource,
        [string]$Database = 'master',
        [string]$User,
        [string]$Password,
        [switch]$WindowsAuth
    )
    Add-Type -AssemblyName System.Data -ErrorAction SilentlyContinue
    # NOTE: SqlConnectionStringBuilder is a dictionary to PowerShell, so
    # "$csb.DataSource = ..." is stored as an unknown key named "DataSource" and
    # the connection later dies with "Keyword not supported: 'DataSource'".
    # Always set the real keywords through the indexer.
    $csb = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $csb['Data Source'] = $DataSource
    $csb['Initial Catalog'] = $Database
    $csb['Connect Timeout'] = 20
    if ($WindowsAuth) {
        $csb['Integrated Security'] = $true
    } else {
        $csb['User ID'] = $User
        $csb['Password'] = $Password
    }
    try { $csb['Encrypt'] = $false } catch { }
    try { $csb['TrustServerCertificate'] = $true } catch { }
    $check = Test-SqlConnectionString -ConnectionString $csb.ConnectionString
    if (-not $check.Valid) { throw $check.Message }
    return [pscustomobject]@{
        Kind = 'sql'; DataSource = $DataSource; Database = $Database
        ConnectionString = $csb.ConnectionString; User = $User; WindowsAuth = [bool]$WindowsAuth
    }
}

function New-SimProvider {
    param([Parameter(Mandatory)][string]$FixturePath)
    $raw = Get-Content -LiteralPath $FixturePath -Raw -Encoding UTF8
    $data = $raw | ConvertFrom-Json
    $tables = New-Object System.Collections.ArrayList
    foreach ($t in $data.tables) {
        [void]$tables.Add([pscustomobject]@{
            Name = [string]$t.name; Schema = 'dbo'
            Columns = @($t.columns | ForEach-Object { [string]$_ })
            Rows = @($t.rows)
        })
    }
    return [pscustomobject]@{ Kind = 'sim'; FixturePath = $FixturePath; Tables = $tables }
}

function Get-SqlErrorInfo {
    param($ErrorRecord)
    $ex = $ErrorRecord.Exception
    $number = 0
    $message = [string]$ex.Message
    while ($ex) {
        if ($ex -is [System.Data.SqlClient.SqlException]) {
            $number = [int]$ex.Number
            $message = [string]$ex.Message
            break
        }
        $ex = $ex.InnerException
    }
    return [pscustomobject]@{ Number = $number; Message = $message }
}

function Invoke-SqlReader {
    param([pscustomobject]$Provider, [string]$Query, [int]$Timeout = 120)
    Add-Type -AssemblyName System.Data -ErrorAction SilentlyContinue
    $conn = New-Object System.Data.SqlClient.SqlConnection $Provider.ConnectionString
    try {
        $conn.Open()
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = $Query
        $cmd.CommandTimeout = $Timeout
        $reader = $cmd.ExecuteReader()
        $columns = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $reader.FieldCount; $i++) { [void]$columns.Add($reader.GetName($i)) }
        $rows = New-Object System.Collections.ArrayList
        while ($reader.Read()) {
            $vals = New-Object object[] $reader.FieldCount
            for ($i = 0; $i -lt $reader.FieldCount; $i++) {
                $v = $reader.GetValue($i)
                if ($v -is [System.DBNull]) { $vals[$i] = $null } else { $vals[$i] = $v }
            }
            [void]$rows.Add($vals)
        }
        $reader.Close()
        return [pscustomobject]@{ Columns = @($columns); Rows = @($rows) }
    } finally { $conn.Dispose() }
}

function Invoke-SqlNonQuery {
    param([pscustomobject]$Provider, [string]$Query, [int]$Timeout = 0)
    Add-Type -AssemblyName System.Data -ErrorAction SilentlyContinue
    $conn = New-Object System.Data.SqlClient.SqlConnection $Provider.ConnectionString
    try {
        $conn.Open()
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = $Query
        $cmd.CommandTimeout = $Timeout
        [void]$cmd.ExecuteNonQuery()
        return $true
    } finally { $conn.Dispose() }
}

function Get-SqlScalar {
    param([pscustomobject]$Provider, [string]$Query, [int]$Timeout = 60)
    $r = Invoke-SqlReader -Provider $Provider -Query $Query -Timeout $Timeout
    if ($r.Rows.Count -gt 0 -and $r.Rows[0].Length -gt 0) { return $r.Rows[0][0] }
    return $null
}

function Connect-SqlAuto {
    param(
        [string]$DataSource, [string]$User, [string]$Password,
        [System.Collections.ArrayList]$Fixes, [System.Collections.ArrayList]$Warnings
    )
    # 1) Windows authentication (the normal case on a workstation install)
    $attempts = New-Object System.Collections.ArrayList
    [void]$attempts.Add([pscustomobject]@{ Mode = 'windows'; User = ''; Password = '' })
    if ($User) { [void]$attempts.Add([pscustomobject]@{ Mode = 'sql'; User = $User; Password = $Password }) }

    $last = $null
    foreach ($a in $attempts) {
        try {
            $p = New-SqlProvider -DataSource $DataSource -Database 'master' -User $a.User -Password $a.Password -WindowsAuth:($a.Mode -eq 'windows')
            [void](Get-SqlScalar -Provider $p -Query 'SELECT @@VERSION')
            return $p
        } catch {
            $last = Get-SqlErrorInfo -ErrorRecord $_
            if ($last.Number -eq 18456) {
                [void]$Warnings.Add("Login failed with $($a.Mode) authentication on $DataSource (SQL error 18456).")
                continue
            }
            if ($last.Message -match '(?i)pre-login|common algorithm|SSL Provider|TLS|encryption') {
                throw (New-MedKitStop -Code $last.Number `
                    -Ar "SQL Server على $DataSource رفض الاتصال بسبب اختلاف التشفير — بيحصل لما إنستانس قديم (2000 مثلاً) يتكلم مع ويندوز حديث مش بيسمح بـTLS القديم. الحل: افتح النسخة على إنستانس أحدث على نفس الجهاز. نص الخطأ: $($last.Message)" `
                    -En "SQL Server on $DataSource refused the connection because of a TLS/encryption mismatch. Original message: $($last.Message)" -Detail $last.Message)
            }
            throw
        }
    }
    $en = "Could not log in to SQL Server on $DataSource. Tried Windows authentication"
    if ($User) { $en += " and SQL login '$User'" }
    $en += ". Last error: $($last.Message)"
    $tried = 'دخول ويندوز'
    if ($User) { $tried = 'دخول ويندوز ودخول SQL بالحساب ' + $User }
    $ar = 'مقدرناش ندخل على SQL Server على ' + $DataSource + '. جربنا ' + $tried + '. آخر خطأ: ' + $last.Message + ' (كود ' + $last.Number + ')'
    throw (New-MedKitStop -Code $last.Number -Ar $ar -En $en -Detail $last.Message)
}

function Copy-FileForSqlService {
    param([string]$Path, [string]$StagingDir, [System.Collections.ArrayList]$Fixes)
    if (-not (Test-Path $StagingDir)) { New-Item -ItemType Directory -Path $StagingDir -Force | Out-Null }
    $target = Join-Path $StagingDir ([System.IO.Path]::GetFileName($Path))
    Copy-Item -LiteralPath $Path -Destination $target -Force
    try { & icacls.exe $target /grant 'NT AUTHORITY\NETWORK SERVICE:(R)' /T | Out-Null } catch { }
    try { & icacls.exe $target /grant 'NT AUTHORITY\SYSTEM:(R)' /T | Out-Null } catch { }
    [void]$Fixes.Add("Copied the backup to a staging folder the SQL Server service can read: $target")
    return $target
}

function Restore-BackupToDatabase {
    param(
        [pscustomobject]$Provider,
        [string]$BackupPath,
        [string]$DatabaseName,
        [string]$StagingDir,
        [System.Collections.ArrayList]$Fixes,
        [System.Collections.ArrayList]$Warnings
    )
    $path = $BackupPath
    $fileList = $null
    $copyTried = $false

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $escaped = $path.Replace("'", "''")
            $fileList = Invoke-SqlReader -Provider $Provider -Query "RESTORE FILELISTONLY FROM DISK = N'$escaped'" -Timeout 300
            break
        } catch {
            $e = Get-SqlErrorInfo -ErrorRecord $_
            $isAccess = ($e.Number -eq 3201) -or ($e.Number -eq 5120) -or ($e.Message -match 'Access is denied|Operating system error 5')
            if ($isAccess -and -not $copyTried) {
                [void]$Warnings.Add("SQL Server could not read the file in place (error $($e.Number)); staging a copy.")
                $path = Copy-FileForSqlService -Path $BackupPath -StagingDir $StagingDir -Fixes $Fixes
                $copyTried = $true
                continue
            }
            throw (Get-BackupErrorMessage -Number $e.Number -Message $e.Message -Path $BackupPath)
        }
    }
    if (-not $fileList -or $fileList.Rows.Count -eq 0) {
        throw (New-MedKitStop -Ar "النسخة '$([System.IO.Path]::GetFileName($BackupPath))' مفتوحة بس مفيهاش أي ملفات جوّاها — يبقى هي تالفة أو مش نسخة قاعدة بيانات. جرّب نسخة تانية من فولدر Backup." -En 'RESTORE FILELISTONLY returned no files; the backup is damaged or holds no database.')
    }

    $dataDir = $null
    try { $dataDir = [string](Get-SqlScalar -Provider $Provider -Query "SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(400))") } catch { }
    if ([string]::IsNullOrWhiteSpace($dataDir) -or $dataDir -eq '') {
        try {
            $mp = Invoke-SqlReader -Provider $Provider -Query "SELECT physical_name FROM sys.master_files WHERE database_id = 1"
            if ($mp.Rows.Count -gt 0) { $dataDir = [System.IO.Path]::GetDirectoryName([string]$mp.Rows[0][0]) }
        } catch {
            try {
                $mp = Invoke-SqlReader -Provider $Provider -Query "SELECT filename FROM sysaltfiles WHERE dbid = 1"
                if ($mp.Rows.Count -gt 0) { $dataDir = [System.IO.Path]::GetDirectoryName([string]$mp.Rows[0][0]) }
            } catch { }
        }
    }
    if ([string]::IsNullOrWhiteSpace($dataDir)) { $dataDir = 'C:\Program Files\Microsoft SQL Server\MSSQL\Data' }
    if (-not (Test-Path $dataDir)) { $dataDir = $env:TEMP }

    $moves = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($row in $fileList.Rows) {
        $logical = [string]$row[0]
        $type = [string]$row[2]
        $ext = if ($type -eq 'L') { '.ldf' } else { '.mdf' }
        $target = Join-Path $dataDir ("$DatabaseName`_$i$ext")
        $logicalEsc = $logical.Replace("'", "''")
        $targetEsc = $target.Replace("'", "''")
        [void]$moves.Add("MOVE N'$logicalEsc' TO N'$targetEsc'")
        $i++
    }
    $moveClause = ($moves -join ', ')
    $sql = "RESTORE DATABASE [$DatabaseName] FROM DISK = N'$($path.Replace("'", "''"))' WITH $moveClause, RECOVERY, REPLACE, STATS = 10"
    try {
        [void](Invoke-SqlNonQuery -Provider $Provider -Query $sql -Timeout 0)
        [void]$Fixes.Add("Restored the backup into a temporary database [$DatabaseName] (files placed in $dataDir).")
    } catch {
        $e = Get-SqlErrorInfo -ErrorRecord $_
        if ($e.Number -eq 1801) {
            [void]$Warnings.Add('The temporary database already existed; retrying with a new name.')
            $newName = $DatabaseName + '_2'
            $sql2 = "RESTORE DATABASE [$newName] FROM DISK = N'$($path.Replace("'", "''"))' WITH $moveClause, RECOVERY, REPLACE, STATS = 10"
            [void](Invoke-SqlNonQuery -Provider $Provider -Query $sql2 -Timeout 0)
            return $newName
        }
        throw (Get-BackupErrorMessage -Number $e.Number -Message $e.Message -Path $BackupPath)
    }
    return $DatabaseName
}

function Drop-TempDatabase {
    <#
      "Dropped" has to mean the database is gone, not that a statement was sent.
      The drop is retried, then verified with DB_ID before anyone says it worked.
    #>
    param([pscustomobject]$Provider, [string]$DatabaseName, [int]$Attempts = 3)
    $result = [pscustomobject]@{ Dropped = $false; StillThere = $true; Error = ''; Attempts = 0 }
    # SqlClient pools connections per database. A pooled connection still counts as
    # "in use", and DROP DATABASE refuses. Empty the pools first, every attempt.
    try { [System.Data.SqlClient.SqlConnection]::ClearAllPools() } catch { }
    $q = @"
IF DB_ID(N'$DatabaseName') IS NOT NULL
BEGIN
  ALTER DATABASE [$DatabaseName] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
  DROP DATABASE [$DatabaseName];
END
"@
    # The provider we were handed points AT the database we want to drop, and SQL
    # Server refuses to drop the database its own session is sitting in. Talk to
    # master instead, whichever provider came in.
    $master = $Provider
    try {
        if ($Provider.Kind -eq 'sql' -and $Provider.Database -ne 'master') {
            $master = New-SqlProvider -DataSource $Provider.DataSource -Database 'master' -User $Provider.User -WindowsAuth:([bool]$Provider.WindowsAuth)
        }
    } catch { $master = $Provider }
    for ($i = 1; $i -le $Attempts; $i++) {
        $result.Attempts = $i
        try { [System.Data.SqlClient.SqlConnection]::ClearAllPools() } catch { }
        try { [void](Invoke-SqlNonQuery -Provider $master -Query $q -Timeout 300) }
        catch { $result.Error = $_.Exception.Message }
        Start-Sleep -Milliseconds 800
        try {
            $still = Get-SqlScalar -Provider $master -Query "SELECT DB_ID(N'$DatabaseName')"
            if ($null -eq $still -or [string]::IsNullOrWhiteSpace([string]$still)) {
                $result.Dropped = $true; $result.StillThere = $false; $result.Error = ''
                return $result
            }
        } catch { }
    }
    return $result
}

# ---- provider-neutral table access ---------------------------------------
function Get-ProviderTables {
    param([pscustomobject]$Provider)
    if ($Provider.Kind -eq 'sim') {
        return @($Provider.Tables | ForEach-Object { [pscustomobject]@{ Schema = $_.Schema; Name = $_.Name } })
    }
    $q = "SELECT TABLE_SCHEMA, TABLE_NAME FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_NAME"
    $r = Invoke-SqlReader -Provider $Provider -Query $q
    return @($r.Rows | ForEach-Object { [pscustomobject]@{ Schema = [string]$_[0]; Name = [string]$_[1] } })
}

function Get-ProviderColumns {
    param([pscustomobject]$Provider, [string]$Schema, [string]$Table)
    if ($Provider.Kind -eq 'sim') {
        $t = $Provider.Tables | Where-Object { $_.Name -eq $Table } | Select-Object -First 1
        if ($t) { return @($t.Columns) }
        return @()
    }
    $q = "SELECT COLUMN_NAME FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = N'$($Schema.Replace("'","''"))' AND TABLE_NAME = N'$($Table.Replace("'","''"))' ORDER BY ORDINAL_POSITION"
    $r = Invoke-SqlReader -Provider $Provider -Query $q
    return @($r.Rows | ForEach-Object { [string]$_[0] })
}

function Get-ProviderTableSample {
    param([pscustomobject]$Provider, [string]$Schema, [string]$Table, [int]$Limit = 30)
    if ($Provider.Kind -eq 'sim') {
        $t = $Provider.Tables | Where-Object { $_.Name -eq $Table } | Select-Object -First 1
        if (-not $t) { return [pscustomobject]@{ Columns = @(); Rows = @() } }
        return [pscustomobject]@{ Columns = @($t.Columns); Rows = @($t.Rows | Select-Object -First $Limit) }
    }
    $q = "SELECT TOP $Limit * FROM [$Schema].[$Table]"
    try { return (Invoke-SqlReader -Provider $Provider -Query $q -Timeout 120) }
    catch { return [pscustomobject]@{ Columns = @(); Rows = @() } }
}

function Get-ProviderColumnSample {
    param([pscustomobject]$Provider, [string]$Schema, [string]$Table, [string]$Column, [int]$Limit = 50)
    if ($Provider.Kind -eq 'sim') {
        $t = $Provider.Tables | Where-Object { $_.Name -eq $Table } | Select-Object -First 1
        if (-not $t) { return @() }
        $idx = [array]::IndexOf([string[]]$t.Columns, $Column)
        if ($idx -lt 0) { return @() }
        return @($t.Rows | Select-Object -First $Limit | ForEach-Object { $_[$idx] })
    }
    $q = "SELECT TOP $Limit [$Column] FROM [$Schema].[$Table] WHERE [$Column] IS NOT NULL"
    try {
        $r = Invoke-SqlReader -Provider $Provider -Query $q -Timeout 120
        return @($r.Rows | ForEach-Object { $_[0] })
    } catch { return @() }
}

function Export-TableToCsv {
    param([pscustomobject]$Provider, [string]$Schema, [string]$Table, [string[]]$Columns, [string]$Path, [hashtable]$DecodeMap = @{})
    $enc = New-Object System.Text.UTF8Encoding($true)
    $count = 0
    if ($Provider.Kind -eq 'sim') {
        $t = $Provider.Tables | Where-Object { $_.Name -eq $Table } | Select-Object -First 1
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine((ConvertTo-CsvLine -Values $Columns))
        foreach ($row in $t.Rows) {
            $vals = @($row | ForEach-Object { $_ })
            for ($c = 0; $c -lt $Columns.Count; $c++) {
                if ($DecodeMap.ContainsKey($Columns[$c]) -and $null -ne $vals[$c]) {
                    $vals[$c] = ConvertWith-Strategy -Text ([string]$vals[$c]) -Strategy $DecodeMap[$Columns[$c]]
                }
            }
            [void]$sb.AppendLine((ConvertTo-CsvLine -Values $vals))
            $count++
        }
        [System.IO.File]::WriteAllText($Path, $sb.ToString(), $enc)
        return $count
    }

    Add-Type -AssemblyName System.Data -ErrorAction SilentlyContinue
    $conn = New-Object System.Data.SqlClient.SqlConnection $Provider.ConnectionString
    try {
        $conn.Open()
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = "SELECT * FROM [$Schema].[$Table]"
        $cmd.CommandTimeout = 0
        $reader = $cmd.ExecuteReader()
        $sw = New-Object System.IO.StreamWriter($Path, $false, $enc)
        $sw.AutoFlush = $false
        try {
            $header = New-Object System.Collections.ArrayList
            $decodeIdx = @{}
            for ($i = 0; $i -lt $reader.FieldCount; $i++) {
                $name = $reader.GetName($i)
                [void]$header.Add($name)
                if ($DecodeMap.ContainsKey($name)) { $decodeIdx[$i] = $DecodeMap[$name] }
            }
            $sw.WriteLine((ConvertTo-CsvLine -Values @($header)))

            # The hot loop. One table can be 6 million rows, so nothing here may call
            # a PowerShell function per cell: the whole row is built in one StringBuilder
            # and written once. Same output as ConvertTo-CsvLine, a fraction of the time.
            $special = [char[]]@(',', '"', "`r", "`n")
            $sb = New-Object System.Text.StringBuilder 4096
            $fields = $reader.FieldCount
            while ($reader.Read()) {
                [void]$sb.Clear()
                for ($i = 0; $i -lt $fields; $i++) {
                    if ($i -gt 0) { [void]$sb.Append(',') }
                    $v = $reader.GetValue($i)
                    if ($v -is [System.DBNull]) { continue }
                    if ($decodeIdx.ContainsKey($i) -and $null -ne $v) {
                        $v = ConvertWith-Strategy -Text ([string]$v) -Strategy $decodeIdx[$i]
                    }
                    if ($v -is [datetime]) { [void]$sb.Append($v.ToString('yyyy-MM-dd HH:mm:ss')); continue }
                    if ($v -is [byte[]]) { [void]$sb.Append([System.Convert]::ToBase64String($v)); continue }
                    $str = [string]$v
                    if ($str.Length -eq 0) { continue }
                    if ($str.IndexOfAny($special) -ge 0) {
                        [void]$sb.Append('"').Append($str.Replace('"', '""')).Append('"')
                    } else {
                        [void]$sb.Append($str)
                    }
                }
                $sw.WriteLine($sb.ToString())
                $count++
            }
        } finally {
            $sw.Dispose(); $reader.Close()
        }
    } finally { $conn.Dispose() }
    return $count
}


# ---- installer verification (SQL Server 2008 R2 SP2 Express) -------------
# Pinned from the official Microsoft page (download id 30438, published 15/07/2024):
#   https://download.microsoft.com/download/0/4/b/04be03cd-eaf3-4797-9d8d-2e08e316c998/SQLEXPR_x64_ENU.exe
# Microsoft publishes no hash on that page, so the tool pins the bytes it fetched
# and ALSO requires a valid Microsoft Authenticode signature. A hash that matches
# but a signature that does not is still a refusal.
$script:SqlInstallerPin = @{
    FileName = 'SQLEXPR_x64_ENU.exe'
    Bytes    = 128331696
    Sha256   = '4372DEC5A5F4B2E48C60DA7B09B5368214FDDBC8CD0C4A0BE5AF2D74522B67F8'
    Version  = '10.50.4000.0'
    Url      = 'https://download.microsoft.com/download/0/4/b/04be03cd-eaf3-4797-9d8d-2e08e316c998/SQLEXPR_x64_ENU.exe'
}

function Get-SqlInstallerPin {
    return $script:SqlInstallerPin.Clone()
}

function Test-SqlInstallerFile {
    <#
      Checks the pinned installer before anyone runs it.
      Verdict: ok | bad | missing | unverified
        unverified = hash and size match but the signature could not be checked on
                     this machine. It is NOT a pass; the caller must not treat it
                     as one (the gate rule: "لم يتم الفحص" never counts as a pass).
    #>
    param(
        [string]$Path,
        [hashtable]$Pin
    )
    if (-not $Pin) { $Pin = $script:SqlInstallerPin }
    $r = [ordered]@{
        Path = $Path; Exists = $false; Bytes = 0; Sha256 = ''; SizeOk = $false; HashOk = $false
        SignatureChecked = $false; SignatureStatus = ''; Signer = ''
        Verdict = 'missing'; Reasons = @()
    }
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $r.Reasons = @("الملف مش موجود: $Path")
        return [pscustomobject]$r
    }
    $r.Exists = $true
    $fi = Get-Item -LiteralPath $Path
    $r.Bytes = [int64]$fi.Length
    $r.Sha256 = (Get-FileSha256 -Path $Path).ToUpperInvariant()
    $r.SizeOk = ($r.Bytes -eq [int64]$Pin.Bytes)
    $r.HashOk = ($r.Sha256 -eq $Pin.Sha256.ToUpperInvariant())
    if (-not $r.SizeOk) { $r.Reasons += "الحجم مختلف: متوقع $($Pin.Bytes) ولقينا $($r.Bytes)" }
    if (-not $r.HashOk) { $r.Reasons += 'البصمة مختلفة عن المثبّتة' }

    $isWin = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) { $isWin = $IsWindows }
    if ($isWin) {
        try {
            $sig = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
            $r.SignatureChecked = $true
            $r.SignatureStatus = [string]$sig.Status
            if ($sig.SignerCertificate) { $r.Signer = [string]$sig.SignerCertificate.Subject }
            if ($sig.Status -ne 'Valid') { $r.Reasons += "توقيع الملف مش صحيح: $($sig.Status)" }
            elseif ($r.Signer -notmatch 'O=Microsoft Corporation') { $r.Reasons += "الملف موقّع بس مش من مايكروسوفت: $($r.Signer)" }
        } catch {
            $r.SignatureChecked = $false
            $r.Reasons += "مقدرتش أفحص التوقيع: $($_.Exception.Message)"
        }
    }

    if (-not $r.SizeOk -or -not $r.HashOk) { $r.Verdict = 'bad' }
    elseif (-not $r.SignatureChecked) { $r.Verdict = 'unverified' }
    elseif ($r.Reasons.Count -gt 0) { $r.Verdict = 'bad' }
    else { $r.Verdict = 'ok' }
    return [pscustomobject]$r
}

function Format-SqlInstallerVerdict {
    param([pscustomobject]$Result)
    switch ($Result.Verdict) {
        'ok'         { return 'الملف سليم: الحجم والبصمة والتوقيع كلهم مطابقين — ينفع يتشغّل' }
        'missing'    { return 'الملف مش موجود — مفيش حاجة تتشغّل' }
        'bad'        { return ('الملف مرفوض: ' + ($Result.Reasons -join ' · ')) }
        'unverified' { return 'الحجم والبصمة مطابقين، بس التوقيع مااتفحصش على الجهاز ده — مش تعتبره سليم' }
        default      { return 'حالة غير معروفة' }
    }
}

# ---- .NET Framework 3.5 (prerequisite for the 2008 R2 setup) ------------
function Test-DotNet35 {
    <#
      Windows 7 ships 3.5.1 in the box. Windows 10/11 removed the payload: the
      feature can only be enabled from Windows Update or from matching install
      media (\\sources\\sxs). Returns what was found and what to do about it.
    #>
    $r = [ordered]@{
        Applicable = $false; Installed = $false; OsName = ''; OsVersion = ''
        NeedsSource = $false; Command = ''; Note = ''
    }
    $isWin = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) { $isWin = $IsWindows }
    if (-not $isWin) {
        $r.Note = 'الفحص ده بيشتغل على ويندوز بس'
        return [pscustomobject]$r
    }
    $r.Applicable = $true
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $r.OsName = [string]$os.Caption
        $r.OsVersion = [string]$os.Version
    } catch { }

    $key = 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v3.5'
    $installed = $false
    if (Test-Path $key) {
        $v = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        if ($v -and ($v.PSObject.Properties.Name -contains 'Install') -and ([int]$v.Install -eq 1)) { $installed = $true }
    }
    # Windows 7 / Server 2008 R2 carry 3.5.1 as part of the OS
    if (-not $installed -and $r.OsVersion -like '6.1.*') { $installed = $true }
    $r.Installed = $installed

    $r.Command = 'DISM /Online /Enable-Feature /FeatureName:NetFx3 /All'
    if (-not $installed) {
        $r.NeedsSource = $true
        $r.Command = 'DISM /Online /Enable-Feature /FeatureName:NetFx3 /All /Source:<مجلد sxs> /LimitAccess'
        $r.Note = 'مش متفعّل. التفعيل محتاج نت (Windows Update) أو مجلد sources\sxs من ISO نفس نسخة الويندوز اللي على الجهاز. من غير واحد فيهم، التسطيب هيفشل بخطأ 0x800F081F.'
    } else {
        $r.NeedsSource = $false
        $r.Note = 'متفعّل — مش محتاج أي خطوة'
    }
    return [pscustomobject]$r
}


# ---- finding and running the bundled installer ---------------------------
function Find-SqlInstaller {
    <#
      The installer ships inside the program folder. Nobody should have to point
      the tool at it, and copying the folder to another machine must just work.
      Looks in the folder itself and the usual sub-folders, one level deep.
    #>
    param([string]$Root)
    $r = [ordered]@{ Found = $false; Path = ''; Searched = @() }
    if ([string]::IsNullOrWhiteSpace($Root)) { return [pscustomobject]$r }
    $name = $script:SqlInstallerPin.FileName
    $dirs = New-Object System.Collections.ArrayList
    [void]$dirs.Add($Root)
    foreach ($sub in @('installers', 'Installer', 'sql', 'SQL', 'tools', 'bin')) {
        $p = Join-Path $Root $sub
        if (Test-Path -LiteralPath $p -PathType Container) { [void]$dirs.Add($p) }
    }
    $r.Searched = @($dirs)
    foreach ($d in $dirs) {
        $cand = Join-Path $d $name
        if (Test-Path -LiteralPath $cand -PathType Leaf) {
            $r.Found = $true; $r.Path = (Resolve-Path -LiteralPath $cand).Path
            return [pscustomobject]$r
        }
        # tolerate a different case or a name with a suffix like (1)
        $hit = Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue |
               Where-Object { $_.Name -ieq $name -or $_.Name -imatch ('^' + [regex]::Escape([System.IO.Path]::GetFileNameWithoutExtension($name)) + '.*\.exe$') } |
               Select-Object -First 1
        if ($hit) { $r.Found = $true; $r.Path = $hit.FullName; return [pscustomobject]$r }
    }
    return [pscustomobject]$r
}

function Get-SqlInstallerDecision {
    <#
      Turns a verification verdict into what the tool is allowed to do next.
      Only a fully verified file may run. "unverified" is a refusal, not a pass.
    #>
    param([string]$Verdict)
    switch ($Verdict) {
        'ok'         { return [pscustomobject]@{ Action = 'run';     Reason = 'الملف متحقق منه بالكامل' } }
        'missing'    { return [pscustomobject]@{ Action = 'missing'; Reason = ('ملف التسطيب مش موجود في فولدر البرنامج. نزّله مرة واحدة من ' + $script:SqlInstallerPin.Url + ' وحطه جنب البرنامج.') } }
        'unverified' { return [pscustomobject]@{ Action = 'refuse';  Reason = 'البصمة مطابقة بس توقيع مايكروسوفت مااتفحصش — مش هشغّله وأنا مش متأكد منه' } }
        default      { return [pscustomobject]@{ Action = 'refuse';  Reason = 'الملف مش مطابق للمثبّت عندنا — مرفوض' } }
    }
}

function Invoke-SqlInstaller {
    <#
      Verifies every time, then runs the silent install. -WhatIf only prints the
      command it would run, which is also how the tests exercise it off Windows.
    #>
    param(
        [string]$Root,
        [string]$InstanceName = 'DN2008',
        [switch]$WhatIf
    )
    $found = Find-SqlInstaller -Root $Root
    if (-not $found.Found) {
        $d = Get-SqlInstallerDecision -Verdict 'missing'
        return [pscustomobject]@{ Action = $d.Action; Message = $d.Reason; Command = ''; Check = $null }
    }
    $check = Test-SqlInstallerFile -Path $found.Path
    $decision = Get-SqlInstallerDecision -Verdict $check.Verdict
    $args = @(
        '/Q', '/ACTION=Install', '/FEATURES=SQLENGINE', "/INSTANCENAME=$InstanceName",
        '/SQLSYSADMINACCOUNTS="BUILTIN\Administrators"',
        '/TCPENABLED=1', '/NPENABLED=0',
        '/IACCEPTSQLSERVERLICENSETERMS', '/SUPPRESSPRIVACYSTATEMENTNOTICE'
    )
    $cmd = '"' + $found.Path + '" ' + ($args -join ' ')
    if ($decision.Action -ne 'run') {
        return [pscustomobject]@{ Action = $decision.Action; Message = $decision.Reason; Command = $cmd; Check = $check }
    }
    if ($WhatIf) {
        return [pscustomobject]@{ Action = 'run'; Message = 'هيشغّل التسطيب الصامت (معاينة بس)'; Command = $cmd; Check = $check }
    }
    $p = Start-Process -FilePath $found.Path -ArgumentList $args -Wait -PassThru
    $ok = ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010)
    return [pscustomobject]@{
        Action = $(if ($ok) { 'installed' } else { 'failed' })
        Message = $(if ($ok) { 'التسطيب خلص' } else { "التسطيب فشل بكود $($p.ExitCode)" })
        Command = $cmd; Check = $check; ExitCode = $p.ExitCode
    }
}


function Test-SqlConnectionString {
    <#
      A misspelled keyword such as "DataSource" kills the run with a dead stop
      from deep inside SqlConnection. Parse it here first so the caller gets one
      clear sentence naming the bad keyword instead.
    #>
    param([string]$ConnectionString)
    $r = [ordered]@{ Valid = $false; Keywords = @(); Unknown = @(); Message = '' }
    if ([string]::IsNullOrWhiteSpace($ConnectionString)) {
        $r.Message = 'نص الاتصال فاضي'
        return [pscustomobject]$r
    }
    Add-Type -AssemblyName System.Data -ErrorAction SilentlyContinue
    try {
        $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder($ConnectionString)
        $r.Valid = $true
        $r.Keywords = @($b.Keys)
        return [pscustomobject]$r
    } catch {
        $msg = $_.Exception.Message
        $bad = ''
        if ($msg -match "Keyword not supported:\s*'([^']+)'") { $bad = $Matches[1] }
        if ($bad) {
            $r.Unknown = @($bad)
            $r.Message = "كلمة غير معروفة في نص الاتصال: '$bad'. الصح 'Data Source' بمسافة، مش 'DataSource'."
        } else {
            $r.Message = "نص الاتصال مش سليم: $msg"
        }
        return [pscustomobject]$r
    }
}
