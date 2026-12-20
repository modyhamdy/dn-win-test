# Digital Nerve Med Kit - core logic (no Windows/SQL dependency, fully unit-tested)
# Loaded by MedKit.ps1 via dot-source.

$script:MedKitVersion = '0.2.0'

function Get-FileSha256 {
    param([Parameter(Mandatory)][string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::OpenRead($Path)
    try { $hash = $sha.ComputeHash($fs) } finally { $fs.Dispose(); $sha.Dispose() }
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}

# ---- stopping with a reason the user can act on ---------------------------
# Every stop that a person will read carries two sentences: Arabic for the
# window, English for a console that cannot render Arabic. The SQL error
# number travels with it so a technician can search for it.
function New-MedKitStop {
    param([string]$Ar, [string]$En = '', [int]$Code = 0, [string]$Detail = '')
    if (-not $En) { $En = $Ar }
    $ex = New-Object System.Exception $Ar
    $ex.Data['Ar'] = $Ar
    $ex.Data['En'] = $En
    $ex.Data['Code'] = $Code
    if ($Detail) { $ex.Data['Detail'] = $Detail }
    return $ex
}

function Get-StopText {
    <# Pulls the Arabic and English sentences out of whatever was thrown. #>
    param($ErrorRecord, [switch]$English)
    $ex = $null
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ex = $ErrorRecord.Exception }
    elseif ($ErrorRecord -is [System.Exception]) { $ex = $ErrorRecord }
    $ar = ''; $en = ''; $code = 0
    if ($ex) {
        try { if ($ex.Data.Contains('Ar')) { $ar = [string]$ex.Data['Ar'] } } catch { }
        try { if ($ex.Data.Contains('En')) { $en = [string]$ex.Data['En'] } } catch { }
        try { if ($ex.Data.Contains('Code')) { $code = [int]$ex.Data['Code'] } } catch { }
        if (-not $ar) { $ar = [string]$ex.Message }
        if (-not $en) { $en = [string]$ex.Message }
    }
    if ($English) { return $en }
    return $ar
}

function Get-BackupErrorMessage {
    <#
      Turns a SQL Server restore failure into the sentence the pharmacy owner
      reads. The rule: name what is wrong with THIS file and what to do next;
      never print a bare error number without a sentence around it.
    #>
    param([int]$Number = 0, [string]$Message = '', [string]$Path = '')
    $m = [string]$Message
    $name = if ($Path) { [System.IO.Path]::GetFileName($Path) } else { 'الملف' }

    $isCorrupt = ($Number -in @(3241, 3242, 3243, 3203, 3234, 3231)) -or ($m -match '(?i)incorrectly formed|can not be read|invalid format|media family')
    $isNewer = ($Number -eq 3169) -or ($m -match '(?i)newer version|version \d+.*incompatible')
    $isEncrypted = ($Number -in @(33111, 33112, 33101, 33102)) -or ($m -match '(?i)server certificate|encryption|master key')
    $isAccess = ($Number -in @(3201, 5120, 5123)) -or ($m -match '(?i)Access is denied|Operating system error 5')
    $isSpace = ($Number -eq 3257) -or ($m -match '(?i)insufficient.*space|There is insufficient disk space')
    $isPermission = ($Number -in @(262, 15247, 3101)) -or ($m -match '(?i)CREATE DATABASE permission denied|exclusive access')

    if ($isCorrupt) {
        return (New-MedKitStop -Code $Number `
            -Ar ("الملف '$name' مش نسخة SQL Server سليمة — إما إنه اتقطع أثناء النسخ (حجمه ناقص) أو إنه مش ملف باك أب أصلاً. اتأكد من ملف النسخة الأصلي في فولدر Backup بتاع بي-كونكت، وجرب تاخد نسخة جديدة من البرنامج. (كود SQL: $Number)") `
            -En "The file '$name' is not a readable SQL Server backup (error $Number). It is truncated or not a backup at all." -Detail $m)
    }
    if ($isNewer) {
        return (New-MedKitStop -Code $Number `
            -Ar ("النسخة '$name' متاخدة من إصدار SQL Server أحدث من اللي على الجهاز ده. حل من اتنين: افتحها على الجهاز اللي فيه نفس الإصدار أو أحدث، أو رقّي SQL Server على الجهاز ده. (كود SQL: $Number)") `
            -En "The backup '$name' comes from a newer SQL Server than the one installed here (error $Number)." -Detail $m)
    }
    if ($isEncrypted) {
        return (New-MedKitStop -Code $Number `
            -Ar ("النسخة '$name' مشفّرة، والمفتاح أو الشهادة اللي بتفكها مش موجودة على الجهاز ده. اطلب من اللي عمل النسخة المفتاح، أو خُد نسخة غير مشفّرة. (كود SQL: $Number)") `
            -En "The backup '$name' is encrypted and its certificate/key is not on this machine (error $Number)." -Detail $m)
    }
    if ($isAccess) {
        return (New-MedKitStop -Code $Number `
            -Ar ("SQL Server مش قادر يقرا الملف '$name' — صلاحيات القراءة على الفولدر مش مسمحاله. انقل النسخة لفولدر زي C:\ProgramData\DigitalNerveMedKit\staging وشغّل تاني، أو ادي حساب الخدمة صلاحية على الفولدر. (كود SQL: $Number)") `
            -En "SQL Server cannot read '$name' (error $Number): the service account has no read access to that folder." -Detail $m)
    }
    if ($isSpace) {
        return (New-MedKitStop -Code $Number `
            -Ar ("مساحة القرص مش كفاية لفك النسخة '$name'. النسخة نفسها محتاجة حوالي ضعف حجمها فاضي. فضّي مساحة وجرب تاني. (كود SQL: $Number)") `
            -En "Not enough disk space to restore '$name' (error $Number)." -Detail $m)
    }
    if ($isPermission) {
        return (New-MedKitStop -Code $Number `
            -Ar ("مش معانا صلاحية كافية على SQL Server عشان نعمل قاعدة مؤقتة. شغّل الميديكال كيت كمسؤول، أو ادي حسابك صلاحية sysadmin على الإنستانس. (كود SQL: $Number)") `
            -En "Not enough SQL Server permission to create the temporary database (error $Number)." -Detail $m)
    }
    return (New-MedKitStop -Code $Number `
        -Ar ("SQL Server رفض يفتح النسخة '$name'. السبب اللي رجع منه: $m (كود SQL: $Number)") `
        -En "SQL Server refused to restore '$name' (error $Number): $m" -Detail $m)
}

# ---- backup file sniffing -------------------------------------------------
# B-Connect writes a renamed SQL Server backup every 2 hours (.Gen).
# SQL Server backups are MTF containers: they start with the ASCII magic TAPE.
function Test-SqlBackupFile {
    param([Parameter(Mandatory)][string]$Path)
    $res = [pscustomobject]@{
        IsSqlBackup = $false; IsZip = $false; Magic = ''; TapeOffset = -1
        HasSqlServerTag = $false; Reason = ''
    }
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $len = [int][Math]::Min(1048576, $fs.Length)
        $buf = New-Object byte[] $len
        $read = $fs.Read($buf, 0, $len)
    } finally { $fs.Dispose() }

    if ($read -ge 4 -and $buf[0] -eq 0x50 -and $buf[1] -eq 0x4B) {
        $res.IsZip = $true; $res.Reason = 'zip archive'
        return $res
    }
    $res.Magic = [System.Text.Encoding]::ASCII.GetString($buf, 0, [Math]::Min(4, $read))
    $ascii = [System.Text.Encoding]::ASCII.GetString($buf, 0, $read)
    $res.HasSqlServerTag = $ascii.Contains('SQL Server')

    $offset = -1
    for ($i = 0; $i -le $read - 4; $i += 1) {
        if ($buf[$i] -eq 0x54 -and $buf[$i + 1] -eq 0x41 -and $buf[$i + 2] -eq 0x50 -and $buf[$i + 3] -eq 0x45) {
            $offset = $i; break
        }
    }
    $res.TapeOffset = $offset
    if ($offset -eq 0) {
        $res.IsSqlBackup = $true
        $res.Reason = if ($res.HasSqlServerTag) { 'SQL Server backup (MTF, SQL Server tag found)' } else { 'SQL Server backup (MTF header)' }
        return $res
    }
    if ($offset -gt 0) {
        $res.Reason = "MTF header found at offset $offset (unusual, needs verification)"
        return $res
    }
    $res.Reason = if ($res.HasSqlServerTag) { 'contains SQL Server tag but no MTF header' } else { 'not a SQL Server backup' }
    return $res
}

# ---- B-Connect Arabic text ------------------------------------------------
# B-Connect stores Arabic item names as reversed, single-byte (code page) text.
# We do not assume one encoding: every plausible repair is scored and the best wins.
# Ratio of characters that really are Arabic letters. This decides whether a column
# arrived as readable Arabic or as single-byte mojibake that still needs decoding.
function Get-ArabicCharRatio {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return 0.0 }
    $ar = 0; $tot = 0
    foreach ($ch in $Text.ToCharArray()) {
        $c = [int]$ch
        $tot++
        if (($c -ge 0x0600 -and $c -le 0x06FF) -or ($c -ge 0xFB50 -and $c -le 0xFDFF) -or ($c -ge 0xFE70 -and $c -le 0xFEFF)) { $ar++ }
    }
    if ($tot -eq 0) { return 0.0 }
    return [Math]::Round($ar / $tot, 4)
}

# Reversing Arabic keeps every letter, so letter counts cannot tell direction.
# Word order can: the article and the common endings sit at word starts in real
# Arabic and at word ends once the text is reversed. Measured per 1000 characters.
$script:ArabicBigrams = @('ال', 'وال', 'بال', 'ية', 'ون', 'ات', 'ين', 'من', 'في', 'عل', 'إل', 'ها', 'مع', 'التي', 'الم')

function Get-ArabicPlausibility {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return 0.0 }
    $hits = 0
    foreach ($b in $script:ArabicBigrams) {
        $hits += ([regex]::Matches($Text, [regex]::Escape($b))).Count
    }
    return [Math]::Round((1000.0 * $hits) / [Math]::Max(1, $Text.Length), 2)
}

function Get-LegacyEncoding {
    param([int]$CodePage = 1256)
    try {
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            try { [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance) } catch { }
        }
        return [System.Text.Encoding]::GetEncoding($CodePage)
    } catch { return [System.Text.Encoding]::GetEncoding(28591) }
}

function Reverse-StringChars {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $a = $Text.ToCharArray(); [array]::Reverse($a); return (-join $a)
}

function ConvertFrom-BConnectText {
    param([string]$Text, [int]$CodePage = 1256)
    if ([string]::IsNullOrWhiteSpace($Text)) { return [pscustomobject]@{ Text = $Text; Strategy = 'empty'; Ratio = 0.0 } }
    $enc = Get-LegacyEncoding -CodePage $CodePage
    $latin = Get-LegacyEncoding -CodePage 28591
    $cands = New-Object System.Collections.ArrayList
    [void]$cands.Add([pscustomobject]@{ Text = $Text; Strategy = 'as-is' })
    try {
        $b = $latin.GetBytes($Text)
        [array]::Reverse($b)
        [void]$cands.Add([pscustomobject]@{ Text = $enc.GetString($b); Strategy = 'bytes-reverse' })
        [void]$cands.Add([pscustomobject]@{ Text = $enc.GetString($latin.GetBytes($Text)); Strategy = 'legacy' })
    } catch { }
    $best = $cands[0]; $bestRatio = -1.0
    foreach ($c in $cands) {
        $r = Get-ArabicCharRatio -Text $c.Text
        if ($r -gt $bestRatio) { $bestRatio = $r; $best = $c }
    }
    return [pscustomobject]@{ Text = $best.Text; Strategy = $best.Strategy; Ratio = $bestRatio }
}

# One short value is genuinely ambiguous (reversed Arabic is still Arabic letters),
# so the decision is made for the whole column from all its sampled values and the
# evidence is recorded for the report.
function Resolve-TextColumnStrategy {
    param([object[]]$Samples, [int]$CodePage = 1256)
    $vals = @($Samples | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })
    if ($vals.Count -eq 0) { return [pscustomobject]@{ Strategy = 'as-is'; Evidence = 'no sample values' } }

    $asIsRatio = 0.0
    foreach ($v in $vals) { $asIsRatio += (Get-ArabicCharRatio -Text $v) }
    $asIsRatio = $asIsRatio / $vals.Count

    if ($asIsRatio -lt 0.5) {
        # single-byte text: find the decode that turns it into Arabic
        $best = 'as-is'; $bestRatio = $asIsRatio
        foreach ($s in @('bytes-reverse', 'legacy')) {
            $sum = 0.0
            foreach ($v in $vals) { $sum += (Get-ArabicCharRatio -Text (ConvertWith-Strategy -Text $v -Strategy $s -CodePage $CodePage)) }
            $avg = $sum / $vals.Count
            if ($avg -gt $bestRatio) { $bestRatio = $avg; $best = $s }
        }
        if ($best -ne 'as-is' -and $bestRatio -gt ($asIsRatio + 0.3)) {
            return [pscustomobject]@{ Strategy = $best; Evidence = ('Arabic letters in the column: {0:P0} before decoding, {1:P0} after {2}' -f $asIsRatio, $bestRatio, $best) }
        }
        return [pscustomobject]@{ Strategy = 'as-is'; Evidence = ('column is mostly single-byte text ({0:P0} Arabic) and no decode improved it' -f $asIsRatio) }
    }

    # already Arabic: decide whether the words are stored backwards
    $fwd = 0.0; $rev = 0.0
    foreach ($v in $vals) {
        $fwd += (Get-ArabicPlausibility -Text $v)
        $rev += (Get-ArabicPlausibility -Text (Reverse-StringChars $v))
    }
    if ($rev -gt ($fwd * 1.5) -and ($rev - $fwd) -gt 5) {
        return [pscustomobject]@{ Strategy = 'reverse'; Evidence = ('words read better backwards: plausibility {0:N1} as stored vs {1:N1} reversed, over {2} values' -f $fwd, $rev, $vals.Count) }
    }
    return [pscustomobject]@{ Strategy = 'as-is'; Evidence = ('words read correctly as stored: plausibility {0:N1} as stored vs {1:N1} reversed, over {2} values' -f $fwd, $rev, $vals.Count) }
}

function ConvertWith-Strategy {
    param([string]$Text, [string]$Strategy, [int]$CodePage = 1256)
    if ([string]::IsNullOrEmpty($Text) -or $Strategy -eq 'as-is') { return $Text }
    switch ($Strategy) {
        'reverse' { return (Reverse-StringChars $Text) }
        'bytes-reverse' {
            $latin = Get-LegacyEncoding -CodePage 28591
            $enc = Get-LegacyEncoding -CodePage $CodePage
            $b = $latin.GetBytes($Text); [array]::Reverse($b); return $enc.GetString($b)
        }
        'reverse+legacy' {
            $latin = Get-LegacyEncoding -CodePage 28591
            $enc = Get-LegacyEncoding -CodePage $CodePage
            return $enc.GetString($latin.GetBytes((Reverse-StringChars $Text)))
        }
        default { return $Text }
    }
}

# ---- version numbers ------------------------------------------------------
# The program compares only the first three numeric parts. That is why 0.1.28.3
# was never seen as newer than 0.1.28.2 and had to be renumbered 0.1.29.
function ConvertTo-VersionParts {
    param([string]$Version)
    if ([string]::IsNullOrWhiteSpace($Version)) { return @(0, 0, 0, 0) }
    $clean = ($Version -replace '^[vV]', '').Trim()
    $parts = @()
    foreach ($p in ($clean -split '[.\-+ ]')) {
        if ($p -match '^\d+$') { $parts += [int]$p } else { $parts += 0 }
    }
    while ($parts.Count -lt 4) { $parts += 0 }
    return $parts
}

function Compare-VersionNumber {
    param([string]$Left, [string]$Right, [int]$Parts = 4)
    $l = ConvertTo-VersionParts $Left
    $r = ConvertTo-VersionParts $Right
    for ($i = 0; $i -lt $Parts; $i++) {
        if ($l[$i] -lt $r[$i]) { return -1 }
        if ($l[$i] -gt $r[$i]) { return 1 }
    }
    return 0
}

function Test-UpdateWouldBeVisible {
    param([string]$Installed, [string]$Candidate)
    return ((Compare-VersionNumber -Left $Candidate -Right $Installed -Parts 3) -gt 0)
}

function Get-VersionAdvice {
    param([string]$Installed, [string]$Candidate)
    if (Test-UpdateWouldBeVisible -Installed $Installed -Candidate $Candidate) {
        return "OK: $Candidate is seen as newer than $Installed by the program's three-part comparison."
    }
    $p = ConvertTo-VersionParts $Installed
    $suggest = '{0}.{1}.{2}' -f $p[0], $p[1], ($p[2] + 1)
    return "REJECTED BY THE PROGRAM: $Candidate is not seen as newer than $Installed (only the first three numbers are compared). Renumber the package to $suggest or higher."
}

# ---- table classification -------------------------------------------------
$script:MedKitDomains = @(
    [pscustomobject]@{ Key = 'returns'; Folder = '04-المرتجعات'; Title = 'المرتجعات'; Rx = '(?i)(ret|return|مرتجع|ارتجاع)' }
    [pscustomobject]@{ Key = 'purchases'; Folder = '03-المشتريات'; Title = 'المشتريات والموردين والفواتير'; Rx = '(?i)(purch|buy|buying|مشتري|توريد)' }
    [pscustomobject]@{ Key = 'sales'; Folder = '02-المبيعات'; Title = 'المبيعات والفواتير'; Rx = '(?i)(sale|sales|bill|invoice|فاتور|مبيع|pos|recipt|receipt)' }
    [pscustomobject]@{ Key = 'cash'; Folder = '06-الدرج-والخزنة-والكاشير'; Title = 'الدرج والخزنة والكاشير والورديات'; Rx = '(?i)(cash|drawer|safe|shift|treas|khaz|درج|خز|كاشير|وردي|تقفيل)' }
    [pscustomobject]@{ Key = 'stock'; Folder = '01-الأدوية-والمخزون'; Title = 'المخزون والصلاحيات والدفعات'; Rx = '(?i)(stock|store|warehouse|balance|batch|expir|مخزن|رصيد|جرد|صلاحي|دفع)' }
    [pscustomobject]@{ Key = 'items'; Folder = '01-الأدوية-والمخزون'; Title = 'الأدوية والأصناف'; Rx = '(?i)(item|items|med|drug|prod|صنف|دواء|دوا|مستحضر)' }
    [pscustomobject]@{ Key = 'customers'; Folder = '05-العملاء-والموردين'; Title = 'العملاء والأرصدة'; Rx = '(?i)(cust|client|عميل|عملاء)' }
    [pscustomobject]@{ Key = 'suppliers'; Folder = '05-العملاء-والموردين'; Title = 'الموردون'; Rx = '(?i)(supp|vendor|مورد|موردين)' }
    [pscustomobject]@{ Key = 'notes'; Folder = '08-الملاحظات'; Title = 'الملاحظات'; Rx = '(?i)(note|notes|memo|notebook|ملاحظ|مذكر)' }
    [pscustomobject]@{ Key = 'reports'; Folder = '07-التقارير'; Title = 'التقارير'; Rx = '(?i)(rep|report|summary|تقرير|تقارير)' }
)

function Resolve-TableDomain {
    param([string]$TableName, [string[]]$Columns = @())
    foreach ($d in $script:MedKitDomains) {
        if ($TableName -match $d.Rx) {
            return [pscustomobject]@{ Key = $d.Key; Folder = $d.Folder; Title = $d.Title; Reason = "name matches $($d.Rx)" }
        }
    }
    # fall back to column signatures when the table name says nothing
    $joined = ($Columns -join ' ')
    if ($joined -match '(?i)(item_?code|item_?id|صنف)') {
        if ($joined -match '(?i)(qty|quantity|كمية)') {
            return [pscustomobject]@{ Key = 'sales'; Folder = '02-المبيعات'; Title = 'المبيعات والفواتير'; Reason = 'columns look like invoice lines' }
        }
        return [pscustomobject]@{ Key = 'items'; Folder = '01-الأدوية-والمخزون'; Title = 'الأدوية والأصناف'; Reason = 'columns reference items' }
    }
    if ($joined -match '(?i)(shift|وردي)') {
        return [pscustomobject]@{ Key = 'cash'; Folder = '06-الدرج-والخزنة-والكاشير'; Title = 'الدرج والخزنة والكاشير والورديات'; Reason = 'columns reference shifts' }
    }
    return [pscustomobject]@{ Key = 'unclassified'; Folder = '09-جداول-غير-مصنفة'; Title = 'جداول لم يتم تصنيفها بعد'; Reason = 'no rule matched; exported as-is so nothing is lost' }
}

function New-SafeFileName {
    param([string]$Name, [int]$MaxLength = 100)
    if ([string]::IsNullOrWhiteSpace($Name)) { return 'unnamed' }
    $bad = [char[]]'<>:"/\|?*'
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Name.ToCharArray()) {
        if ($bad -contains $ch -or [int]$ch -lt 32) { [void]$sb.Append('_') } else { [void]$sb.Append($ch) }
    }
    $s = $sb.ToString().Trim().TrimEnd('.')
    if ($s.Length -gt $MaxLength) { $s = $s.Substring(0, $MaxLength) }
    if ($s.Length -eq 0) { return 'unnamed' }
    return $s
}

# ---- CSV ------------------------------------------------------------------
function Format-CsvCell {
    param($Value)
    if ($null -eq $Value -or $Value -is [System.DBNull]) { return '' }
    if ($Value -is [byte[]]) { return [System.Convert]::ToBase64String($Value) }
    if ($Value -is [datetime]) { return $Value.ToString('yyyy-MM-dd HH:mm:ss') }
    $s = [string]$Value
    if ($s -eq '') { return '' }
    if ($s.IndexOfAny([char[]]@(',', '"', "`r", "`n")) -ge 0) { return '"' + $s.Replace('"', '""') + '"' }
    return $s
}

function ConvertTo-CsvLine {
    param([object[]]$Values)
    $cells = New-Object System.Collections.ArrayList
    foreach ($v in $Values) { [void]$cells.Add((Format-CsvCell $v)) }
    return ($cells -join ',')
}

function Write-CsvFile {
    param([string]$Path, [string[]]$Columns, [object[]]$Rows)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine((ConvertTo-CsvLine -Values $Columns))
    foreach ($r in $Rows) { [void]$sb.AppendLine((ConvertTo-CsvLine -Values $r)) }
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), $enc)
}

# Sortable key so SQL Server versions order correctly (9.0 before 10.50).
function Get-VersionSortKey {
    param([string]$Version)
    $p = ConvertTo-VersionParts $Version
    return ('{0:D5}.{1:D5}.{2:D5}.{3:D5}' -f $p[0], $p[1], $p[2], $p[3])
}

# Minimal RFC4180 reader, so a CSV this tool wrote can be read back and rewritten
# without guessing. Returns an array of rows, each an array of cells.
function Read-CsvFile {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    $rows = New-Object System.Collections.ArrayList
    $cur = New-Object System.Collections.ArrayList
    $sb = New-Object System.Text.StringBuilder
    $inQ = $false
    for ($i = 0; $i -lt $text.Length; $i++) {
        $ch = $text[$i]
        if ($inQ) {
            if ($ch -eq '"') {
                if ($i + 1 -lt $text.Length -and $text[$i + 1] -eq '"') { [void]$sb.Append('"'); $i++ }
                else { $inQ = $false }
            } else { [void]$sb.Append($ch) }
        } else {
            if ($ch -eq '"') { $inQ = $true }
            elseif ($ch -eq ',') { [void]$cur.Add($sb.ToString()); [void]$sb.Clear() }
            elseif ($ch -eq "`r") { }
            elseif ($ch -eq "`n") {
                [void]$cur.Add($sb.ToString()); [void]$sb.Clear()
                [void]$rows.Add(@($cur)); [void]$cur.Clear()
            } else { [void]$sb.Append($ch) }
        }
    }
    if ($sb.Length -gt 0 -or $cur.Count -gt 0) { [void]$cur.Add($sb.ToString()); [void]$rows.Add(@($cur)) }
    return @($rows)
}
