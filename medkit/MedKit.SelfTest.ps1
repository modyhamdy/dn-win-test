# Digital Nerve Med Kit - built-in tests. Run with: MedKit.ps1 -SelfTest
# Every assertion here runs without Windows, SQL Server or a real backup file.

$script:TestFailed = 0
$script:TestPassed = 0

function Assert-True {
    param([bool]$Condition, [string]$Name, [string]$Detail = '')
    if ($Condition) {
        $script:TestPassed++
        Write-Host "  PASS  $Name" -ForegroundColor Green
    } else {
        $script:TestFailed++
        Write-Host "  FAIL  $Name $Detail" -ForegroundColor Red
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Name)
    $ok = ([string]$Expected -eq [string]$Actual)
    Assert-True -Condition $ok -Name $Name -Detail "(expected [$Expected] got [$Actual])"
}

function Invoke-SelfTest {
    $script:TestFailed = 0
    $script:TestPassed = 0
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("medkit-test-" + [Guid]::NewGuid().ToString('N').Substring(0, 6))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null

    try {
        Write-Host 'Med Kit self-test' -ForegroundColor Cyan

        # 1. hashing
        $f = Join-Path $tmp 'abc.txt'
        [System.IO.File]::WriteAllText($f, 'abc')
        Assert-Equal 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' (Get-FileSha256 -Path $f) 'sha256 of "abc"'

        # 2. backup sniffing
        $mtf = Join-Path $tmp 'sample.Gen'
        $bytes = [byte[]](0x54, 0x41, 0x50, 0x45) + [System.Text.Encoding]::ASCII.GetBytes('Microsoft SQL Server 2000 backup' + (' ' * 600))
        [System.IO.File]::WriteAllBytes($mtf, $bytes)
        $r = Test-SqlBackupFile -Path $mtf
        Assert-True -Condition $r.IsSqlBackup -Name 'MTF file is recognised as a SQL Server backup'
        Assert-Equal 0 $r.TapeOffset 'MTF header at offset 0'

        $txt = Join-Path $tmp 'notbackup.txt'
        [System.IO.File]::WriteAllText($txt, 'just a text file, nothing to see')
        $r2 = Test-SqlBackupFile -Path $txt
        Assert-True -Condition (-not $r2.IsSqlBackup) -Name 'a text file is not treated as a backup'

        $zip = Join-Path $tmp 'pack.zip'
        [System.IO.File]::WriteAllBytes($zip, [byte[]](0x50, 0x4B, 0x03, 0x04, 0x00, 0x00))
        $r3 = Test-SqlBackupFile -Path $zip
        Assert-True -Condition $r3.IsZip -Name 'a zip is recognised and will be unpacked'

        # 3. Arabic: B-Connect stores single-byte text backwards
        $name = 'باراسيتامول 500 مجم'
        $cp = Get-LegacyEncoding -CodePage 1256
        $latin = Get-LegacyEncoding -CodePage 28591
        $b = $cp.GetBytes($name); [array]::Reverse($b)
        $stored = $latin.GetString($b)          # what a VARCHAR column hands back
        $dec = ConvertFrom-BConnectText -Text $stored
        Assert-Equal $name $dec.Text 'single-byte reversed item name is recovered'
        Assert-Equal 'bytes-reverse' $dec.Strategy 'the recovery route is named'
        Assert-True -Condition ((Get-ArabicCharRatio $name) -gt 0.7) -Name 'Arabic ratio of real Arabic is high'
        Assert-True -Condition ((Get-ArabicCharRatio $stored) -lt 0.1) -Name 'Arabic ratio of undecoded single-byte text is low'

        $b2 = $cp.GetBytes('أموكسيسيلين 500 مجم'); [array]::Reverse($b2)
        $stored2 = $latin.GetString($b2)
        $b3 = $cp.GetBytes('شاش طبي معقم'); [array]::Reverse($b3)
        $stored3 = $latin.GetString($b3)
        $colStored = @($stored, $stored2, $stored3)
        $resStored = Resolve-TextColumnStrategy -Samples $colStored
        Assert-Equal 'bytes-reverse' $resStored.Strategy 'column of single-byte text is decoded as a whole'
        Assert-True -Condition ($resStored.Evidence -match 'Arabic letters') -Name 'decoding decision carries its evidence'

        # already-correct Arabic must be left alone
        $good = @('الأسبرين 100 مجم', 'الأموكسيسيلين 500', 'الميتفورمين', 'الأوميبرازول 20', 'اللوراتادين', 'الكالسيوم', 'الحديد', 'الفيتامينات')
        $resGood = Resolve-TextColumnStrategy -Samples $good
        Assert-Equal 'as-is' $resGood.Strategy 'correct Arabic is not reversed by mistake'

        # a whole column stored backwards is recognised from all its values together
        $backwards = @($good | ForEach-Object { Reverse-StringChars $_ })
        $resBack = Resolve-TextColumnStrategy -Samples $backwards
        Assert-Equal 'reverse' $resBack.Strategy 'a column stored backwards is detected and reversed'
        Assert-True -Condition ((Get-ArabicPlausibility $good[0]) -gt (Get-ArabicPlausibility (Reverse-StringChars $good[0]))) -Name 'plausibility prefers the correct direction'
        Assert-Equal 'باراسيتامول' (ConvertWith-Strategy -Text (Reverse-StringChars 'باراسيتامول') -Strategy 'reverse') 'strategy applied to a value'

        # 4. version numbers (the 9 Dec fault)
        Assert-Equal 1 (Compare-VersionNumber -Left '0.1.29' -Right '0.1.28.2') '0.1.29 is newer than 0.1.28.2'
        Assert-Equal 0 (Compare-VersionNumber -Left '0.1.28.3' -Right '0.1.28.2' -Parts 3) '0.1.28.3 is NOT newer than 0.1.28.2 in the program'
        Assert-True -Condition (-not (Test-UpdateWouldBeVisible -Installed '0.1.28.2' -Candidate '0.1.28.3')) -Name '0.1.28.3 would never be offered as an update'
        Assert-True -Condition ((Get-VersionAdvice -Installed '0.1.28.2' -Candidate '0.1.28.3') -match '0\.1\.29') -Name 'advice says renumber to 0.1.29'
        Assert-True -Condition ((Get-VersionAdvice -Installed '0.1.28.2' -Candidate '0.1.29') -match '^OK') -Name 'advice accepts 0.1.29'
        Assert-Equal 4 (ConvertTo-VersionParts '1.2').Count 'version parts are padded to four'

        # 5. table classification
        Assert-Equal '02-المبيعات' (Resolve-TableDomain -TableName 'sales_det').Folder 'sales_det goes to sales'
        Assert-Equal '04-المرتجعات' (Resolve-TableDomain -TableName 'sales_return').Folder 'sales_return goes to returns, not sales'
        Assert-Equal '01-الأدوية-والمخزون' (Resolve-TableDomain -TableName 'med_items').Folder 'med_items goes to items'
        Assert-Equal '06-الدرج-والخزنة-والكاشير' (Resolve-TableDomain -TableName 'cash_shift').Folder 'cash_shift goes to the drawer'
        Assert-Equal '05-العملاء-والموردين' (Resolve-TableDomain -TableName 'customers').Folder 'customers goes to customers'
        Assert-Equal '08-الملاحظات' (Resolve-TableDomain -TableName 'notes').Folder 'notes go to notes'
        Assert-Equal '09-جداول-غير-مصنفة' (Resolve-TableDomain -TableName 'zz_tmp_9931').Folder 'unknown table is kept, not dropped'
        Assert-Equal '02-المبيعات' (Resolve-TableDomain -TableName 'tbl_0421' -Columns @('item_code', 'qty', 'price')).Folder 'column signature classifies an unnamed table'

        # 6. file names and CSV
        Assert-Equal 'a_b_c' (New-SafeFileName 'a:b*c') 'illegal characters replaced'
        Assert-Equal 'x' (New-SafeFileName 'x.') 'trailing dot removed'
        Assert-Equal '"a,b"' (Format-CsvCell 'a,b') 'comma is quoted'
        Assert-Equal '"he said ""hi"""' (Format-CsvCell 'he said "hi"') 'quotes are doubled'
        Assert-Equal '' (Format-CsvCell $null) 'null becomes empty'

        $csv = Join-Path $tmp 'out.csv'
        Write-CsvFile -Path $csv -Columns @('الصنف', 'qty') -Rows @(@('باراسيتامول, 500', 12), @('شاش', 3))
        $raw = [System.IO.File]::ReadAllBytes($csv)
        Assert-True -Condition ($raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) -Name 'CSV starts with a UTF-8 BOM (Excel opens Arabic correctly)'
        $lines = [System.IO.File]::ReadAllLines($csv, [System.Text.Encoding]::UTF8)
        Assert-Equal 3 $lines.Count 'CSV has header plus two rows'
        Assert-Equal 'الصنف,qty' $lines[0] 'CSV header'
        Assert-True -Condition ($lines[1].StartsWith('"باراسيتامول, 500"')) -Name 'Arabic cell with a comma is quoted'

        # 7. Digital Nerve owner account discovery (the 9 Dec password fault)
        $dn = Join-Path $tmp 'dn'
        New-Item -ItemType Directory -Path $dn -Force | Out-Null
        $audit = Join-Path $dn 'audit-protected.log'
        $logLines = @(
            '{"ts":"2026-12-09T15:12:01","a":"دخول","d":"october","ok":true}',
            '{"ts":"2026-12-09T15:44:12","a":"دخول","d":"hesham","ok":false,"why":"كلمة مرور خاطئة"}',
            '{"ts":"2026-12-09T15:50:02","a":"مستخدم","d":"owner","role":"owner"}',
            '{"ts":"2026-12-09T15:50:03","a":"مستخدم","d":"october","role":"admin"}'
        )
        [System.IO.File]::WriteAllLines($audit, $logLines, (New-Object System.Text.UTF8Encoding($false)))
        $users = Read-DnAuditUsers -AuditPath $audit
        Assert-True -Condition ($users -contains 'owner') -Name 'owner account found in the audit log'
        Assert-True -Condition ($users -contains 'october') -Name 'other users found in the audit log'
        $authFile = Join-Path $dn 'uninstall-auth.json'
        [System.IO.File]::WriteAllText($authFile, '{"u":"hesham"}')
        $cand = Get-DnOwnerCandidates -DataDir $dn
        Assert-Equal 'owner' $cand.Candidates[0] 'owner account is ranked first, hesham is not'
        Assert-True -Condition ($cand.Evidence.Count -ge 1) -Name 'evidence is recorded for the owner name'

        $netFile = Join-Path $dn 'net.json'
        [System.IO.File]::WriteAllText($netFile, '{"device":"DN-074F0-C059D-01286-0EFA6"}')
        Assert-Equal 'DN-074F0-C059D-01286-0EFA6' (Get-DnDeviceId -DataDir $dn) 'device id read from the data folder'

        $req = Join-Path $tmp 'password-request.json'
        [void](New-DnPasswordRequest -Diag $cand -OutPath $req -VerificationCode 'UK5C4N9B')
        Assert-True -Condition (Test-Path $req) -Name 'password request file written'
        $rj = Get-Content -LiteralPath $req -Raw | ConvertFrom-Json
        Assert-Equal 'UK5C4N9B' $rj.verificationCode 'verification code carried into the request'

        # 8. manifest and report writers
        $ctx = [pscustomobject]@{
            StartedAt = (Get-Date); Mode = 'selftest'; InputPath = $mtf; InputSize = 1024
            InputSha = 'abc'; InputKind = 'sqlbackup'; InputNote = 'test'
            Instance = 'test'; DatabaseName = 'db'; EngineVersion = 'x'; AuthMode = 'none'
            Tables = @([pscustomobject]@{ Name = 'a' }); TotalRows = 2; OutputFiles = 3
            DomainSummary = @([pscustomobject]@{ Folder = '01-الأدوية-والمخزون'; Tables = 1; Rows = 2 })
            TableIndex = @([pscustomobject]@{ Table = 'a'; Folder = '01-الأدوية-والمخزون'; Rows = 2; Columns = 3 })
            Fixes = (New-Object System.Collections.ArrayList); Warnings = (New-Object System.Collections.ArrayList)
            ArabicStrategy = 'reverse'; ArabicColumns = @('a.name=reverse')
        }
        $man = Join-Path $tmp 'manifest.json'
        Write-Manifest -Context $ctx -Path $man
        $mj = Get-Content -LiteralPath $man -Raw | ConvertFrom-Json
        Assert-Equal 'selftest' $mj.mode 'manifest records the mode'
        Assert-Equal 2 $mj.counts.rows 'manifest records row count'
        $rep = Join-Path $tmp 'report.html'
        Write-ReportHtml -Context $ctx -Path $rep
        $html = Get-Content -LiteralPath $rep -Raw
        Assert-True -Condition ($html -match 'dir="rtl"') -Name 'report is right-to-left Arabic'
        Assert-True -Condition ($html -match '01-الأدوية-والمخزون') -Name 'report lists the domain folders'


        # --- import gate -------------------------------------------------
        # the governing rule, in code: a rule that could not run is never a pass
        $nr = @(
            [pscustomobject]@{ id = 'GATE-01'; severity = 'fatal'; status = 'not-checked' }
            [pscustomobject]@{ id = 'GATE-02'; severity = 'warning'; status = 'pass' }
        )
        Assert-Equal 'incomplete' (Get-GateVerdict -Results $nr) 'a run with an unrun check is never "passed"'
        Assert-True -Condition (-not (Test-GateClearsImport 'incomplete')) -Name 'incomplete does not clear the import folder'

        $fr = @([pscustomobject]@{ id = 'GATE-01'; severity = 'fatal'; status = 'fail' })
        Assert-Equal 'blocked' (Get-GateVerdict -Results $fr) 'a fatal failure blocks'
        Assert-True -Condition (-not (Test-GateClearsImport 'blocked')) -Name 'blocked does not clear the import folder'

        $wr = @([pscustomobject]@{ id = 'GATE-02'; severity = 'warning'; status = 'warn' })
        Assert-Equal 'passed-with-warnings' (Get-GateVerdict -Results $wr) 'a warning is a pass with warnings'
        Assert-True -Condition (Test-GateClearsImport 'passed-with-warnings') -Name 'warnings still clear the import folder'

        $okr = @([pscustomobject]@{ id = 'GATE-02'; severity = 'warning'; status = 'pass' })
        Assert-Equal 'passed' (Get-GateVerdict -Results $okr) 'everything passing is a pass'

        # numbers: Arabic-Indic digits, empty, junk
        Assert-Equal 12.5 (ConvertTo-GateNumber '12.5') 'gate reads a plain number'
        Assert-Equal $null (ConvertTo-GateNumber '') 'gate reports an empty cell as unknown, not zero'
        Assert-Equal $null (ConvertTo-GateNumber $null) 'gate reports a null cell as unknown, not zero'
        Assert-True -Condition ($null -eq (ConvertTo-GateNumber '') -and 0 -eq (ConvertTo-GateNumber '0')) -Name 'an empty cell is not the same as a real zero'
        Assert-Equal 1234.5 (ConvertTo-GateNumber '1,234.50') 'gate reads thousands separators'
        Assert-Equal 45 (ConvertTo-GateNumber '٤٥') 'gate reads Arabic-Indic digits'
        Assert-Equal $null (ConvertTo-GateNumber 'abc') 'gate returns null for a cell that is not a number'

        # the discount repair writes the value into the import copy only
        $csv = Join-Path $tmp 'h.csv'
        $enc = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($csv, "bill_no,total_bill,total_des_mon`r`n1,25,5`r`n3,9.5,`r`n4,8,0`r`n", $enc)
        $rowsBack = @(Read-CsvFile -Path $csv)
        Assert-Equal 4 $rowsBack.Count 'csv reader returns header plus three rows'
        Assert-Equal 'total_des_mon' $rowsBack[0][2] 'csv reader keeps the header'
        Assert-Equal '' $rowsBack[2][2] 'csv reader keeps an empty cell empty'

        $fixed = Join-Path $tmp 'h-fixed.csv'
        $n = Repair-InvoiceDiscount -Source $csv -Destination $fixed -IdColumn 'bill_no' -DiscountColumn 'total_des_mon' -Fix @{ '3' = 0.5 }
        Assert-Equal 1 $n 'repair touches exactly one invoice'
        $after = @(Read-CsvFile -Path $fixed)
        Assert-Equal '0.50' $after[2][2] 'repair writes the discount in the copy'
        $before = @(Read-CsvFile -Path $csv)
        Assert-Equal '' $before[2][2] 'repair leaves the original file alone'
        Assert-Equal '0' $after[3][2] 'repair does not touch a real zero'

        # quoted cells survive a round trip through the reader
        $q = Join-Path $tmp 'q.csv'
        [System.IO.File]::WriteAllText($q, "a,b`r`n`"x,y`",`"he said `"`"hi`"`"`"`r`n", $enc)
        $qr = @(Read-CsvFile -Path $q)
        Assert-Equal 'x,y' $qr[1][0] 'csv reader keeps a comma inside quotes'
        Assert-Equal 'he said "hi"' $qr[1][1] 'csv reader keeps escaped quotes'

        # installer verification: missing / wrong size / right file
        $missing = Test-SqlInstallerFile -Path (Join-Path $tmp 'nope.exe')
        Assert-Equal 'missing' $missing.Verdict 'installer: a missing file is missing'
        Assert-True ($missing.Reasons.Count -ge 1) 'installer: missing file explains itself'

        $fake = Join-Path $tmp 'SQLEXPR_x64_ENU.exe'
        [System.IO.File]::WriteAllBytes($fake, [byte[]](1,2,3,4))
        $bad = Test-SqlInstallerFile -Path $fake
        Assert-Equal 'bad' $bad.Verdict 'installer: a wrong file is refused'
        Assert-Equal $false $bad.SizeOk 'installer: wrong size is reported'
        Assert-Equal $false $bad.HashOk 'installer: wrong hash is reported'
        Assert-True ((Format-SqlInstallerVerdict -Result $bad) -like '*مرفوض*') 'installer: refusal text says refused'

        $real = '/downloads/SQLEXPR_x64_ENU.exe'
        if (Test-Path -LiteralPath $real) {
            $ok = Test-SqlInstallerFile -Path $real
            Assert-Equal 128331696 $ok.Bytes 'installer: pinned file has the published byte count'
            Assert-Equal $true $ok.HashOk 'installer: pinned file matches the pinned sha256'
            Assert-Equal 'unverified' $ok.Verdict 'installer: hash-only match is never a pass off Windows'
            Assert-True ((Format-SqlInstallerVerdict -Result $ok) -like '*مش تعتبره سليم*') 'installer: unverified text refuses to call itself safe'
        } else {
            Write-Host '  SKIP  installer: pinned installer not present in /downloads' -ForegroundColor DarkYellow
        }

        # finding the bundled installer without being told where it is
        $appRoot = Join-Path $tmp 'app'
        $sub = Join-Path $appRoot 'installers'
        New-Item -ItemType Directory -Path $sub -Force | Out-Null
        $nf = Find-SqlInstaller -Root $appRoot
        Assert-Equal $false $nf.Found 'installer: not found in an empty program folder'
        $nfMsg = Get-SqlInstallerDecision -Verdict 'missing'
        Assert-Equal 'missing' $nfMsg.Action 'installer: missing tells the tool to stop'
        Assert-True ($nfMsg.Reason -like '*download.microsoft.com*') 'installer: missing message carries the official link'

        Copy-Item -LiteralPath $fake -Destination (Join-Path $sub 'SQLEXPR_x64_ENU.exe')
        $ff = Find-SqlInstaller -Root $appRoot
        Assert-Equal $true $ff.Found 'installer: found inside the installers sub-folder'
        Assert-True ($ff.Path -like '*installers*') 'installer: reports the real path'
        $sameDir = Join-Path $tmp 'app2'
        New-Item -ItemType Directory -Path $sameDir -Force | Out-Null
        Copy-Item -LiteralPath $fake -Destination (Join-Path $sameDir 'SQLEXPR_x64_ENU.exe')
        Assert-Equal $true (Find-SqlInstaller -Root $sameDir).Found 'installer: found beside the program'

        # a tampered file is refused, and only a verified one may run
        $runBad = Invoke-SqlInstaller -Root $appRoot -WhatIf
        Assert-Equal 'refuse' $runBad.Action 'installer: a wrong file is refused before launch'
        Assert-True ($runBad.Check.Verdict -eq 'bad') 'installer: refusal records the verdict'
        Assert-Equal 'run' (Get-SqlInstallerDecision -Verdict 'ok').Action 'installer: a verified file may run'
        Assert-Equal 'refuse' (Get-SqlInstallerDecision -Verdict 'unverified').Action 'installer: unverified never runs'

        # connection strings: the "DataSource" keyword bug that stopped a real run
        $badCs = Test-SqlConnectionString -ConnectionString 'DataSource=.\SQLEXPRESS;Initial Catalog=master'
        Assert-Equal $false $badCs.Valid 'connstr: DataSource without the space is rejected'
        Assert-True ($badCs.Unknown -contains 'DataSource') 'connstr: the bad keyword is named'
        Assert-True ($badCs.Message -like '*Data Source*') 'connstr: the message says what to write instead'
        $goodCs = Test-SqlConnectionString -ConnectionString 'Data Source=.\SQLEXPRESS;Initial Catalog=master;Integrated Security=True'
        Assert-Equal $true $goodCs.Valid 'connstr: a correct string passes'
        $built = New-SqlProvider -DataSource '.\SQLEXPRESS' -Database 'master' -WindowsAuth
        Assert-True ($built.ConnectionString -like '*Data Source=*') 'connstr: the builder emits "Data Source" with a space'
        Assert-True ($built.ConnectionString -notlike '*DataSource=*') 'connstr: the builder never emits "DataSource"'

        # device requirements scan
        $rep = Get-DeviceRequirements -AppRoot $tmp
        Assert-True ($rep.Items.Count -ge 6) 'scan: every requirement is reported'
        foreach ($k in @('windows','sql','netfx','powershell','vcpp','disk','installer')) {
            Assert-True ([bool]($rep.Items | Where-Object { $_.Key -eq $k })) "scan: reports $k"
        }
        Assert-True ($rep.VerdictAr.Length -gt 0) 'scan: there is an Arabic verdict line'
        Assert-True ($rep.VerdictEn.Length -gt 0) 'scan: there is an English verdict line'
        Assert-Equal $true $rep.ReadOnly 'scan: declares itself read-only'
        $en = Format-DeviceRequirements -Report $rep
        Assert-True ($en -notmatch '[^\x00-\x7F]') 'scan: the console text is pure ASCII so it can never look broken'

        # .NET 3.5 detection is a Windows check; off Windows it must say so, not pass
        $fx = Test-DotNet35
        if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
            Assert-Equal $false $fx.Applicable 'netfx35: not applicable off Windows'
            Assert-True ($fx.Note.Length -gt 0) 'netfx35: says why it could not check'
        }

        # ---- engine layer (MedKit.Engine.ps1) ------------------------------
        # The one question the tool must never get wrong: is there a usable SQL
        # Server, and if not, what does the user read?
        $none = Select-MedKitEngine -Inventory @() -AppRoot $tmp
        Assert-Equal $false $none.Ok 'engine: an empty machine has no usable engine'
        Assert-True ($none.MessageAr -match 'مفيش SQL Server') 'engine: the empty message says there is no SQL Server'
        Assert-True ($none.MessageAr -match '[\u0600-\u06FF]') 'engine: the empty message is Arabic'
        Assert-True ($none.MessageEn.Length -gt 0) 'engine: the empty message has an English twin for the console'
        Assert-True ($none.MessageAr -match 'اتفتحش|اتعدل') 'engine: the empty message says the file was not touched'
        if ($none.LocalDb -and $none.LocalDb.RuntimePresent) {
            Assert-True ($none.MessageAr -match 'sqllocaldb create') 'engine: LocalDB present but no instance -> names the one command'
        } else {
            Assert-True ($none.MessageAr -match 'SQL Server Express') 'engine: no engine -> names SQL Server Express'
        }

        # ranking: sysadmin beats a better version, a running engine beats a stopped one
        $mk = {
            param($access, $running, $version)
            [pscustomobject]@{
                Engine = [pscustomobject]@{ DataSource = 'x'; Running = $running; Kind = 'service' }
                Access = $access; Version = $version
            }
        }
        $rSysadmin = & $mk 'sysadmin' $true '10.50.4000.0'
        $rControlNew = & $mk 'control' $true '16.0.1000.0'
        $rStopped = & $mk 'sysadmin' $false '16.0.1000.0'
        Assert-True ((Get-EngineRank -Candidate $rSysadmin) -lt (Get-EngineRank -Candidate $rControlNew)) 'engine: sysadmin outranks CONTROL SERVER even on an older version'
        Assert-True ((Get-EngineRank -Candidate $rSysadmin) -lt (Get-EngineRank -Candidate $rStopped)) 'engine: with equal access, a running engine outranks a stopped one'
        Assert-True ((Get-EngineRank -Candidate $rStopped) -lt (Get-EngineRank -Candidate $rControlNew)) 'engine: sysadmin on a stopped engine still outranks CONTROL SERVER on a running one'
        Assert-True ((Get-EngineRank -Candidate (& $mk 'none' $true '16.0')) -gt (Get-EngineRank -Candidate $rControlNew)) 'engine: no permission ranks last'
        $svcOld = & $mk 'sysadmin' $true '10.50.4000.0'
        $ldbNew = [pscustomobject]@{
            Engine = [pscustomobject]@{ DataSource = '(localdb)\MSSQLLocalDB'; Running = $true; Kind = 'localdb' }
            Access = 'sysadmin'; Version = '17.0.4025.3'
        }
        Assert-True ((Get-EngineRank -Candidate $svcOld) -lt (Get-EngineRank -Candidate $ldbNew)) 'engine: the machine service instance wins over LocalDB even when LocalDB is newer'

        Assert-Equal 'sysadmin' (Get-AccessExplainAr -Candidate ([pscustomobject]@{ Access = 'sysadmin'; Number = 0 })) 'engine: sysadmin explained'
        Assert-True ((Get-AccessExplainAr -Candidate ([pscustomobject]@{ Access = 'no-login'; Number = 18456 })) -match '18456') 'engine: a refused login carries its error number'

        # off Windows the probes must report "not found", never throw and never pass
        $sc = Get-SqlcmdInfo -AppRoot $tmp
        Assert-Equal $false $sc.Found 'engine: sqlcmd reported not found where it is not installed'
        $ldb = Get-LocalDbInfo -AppRoot $tmp
        Assert-Equal $false $ldb.ToolFound 'engine: LocalDB reported absent where it is not installed'
        Assert-True ($ldb.Note.Length -gt 0) 'engine: LocalDB absence carries a note'
        $full = Get-SqlEngineInventory -AppRoot $tmp
        Assert-Equal 0 @($full.Engines).Count 'engine: inventory is empty off Windows'

        # the sentences a user reads when a restore fails
        $eCorrupt = Get-BackupErrorMessage -Number 3241 -Message 'The media family on device is incorrectly formed' -Path 'x.Gen'
        Assert-True ($eCorrupt.Data['Ar'] -match 'مش نسخة SQL Server') 'errors: a corrupt file says it is not a SQL Server backup'
        Assert-True ($eCorrupt.Data['Ar'] -match '3241') 'errors: the SQL number travels with the Arabic sentence'
        Assert-True ($eCorrupt.Data['En'] -notmatch '[\u0600-\u06FF]') 'errors: the English twin is English'
        $eNewer = Get-BackupErrorMessage -Number 3169 -Message 'The database was backed up on a server running version 16.00.1000' -Path 'y.Gen'
        Assert-True ($eNewer.Data['Ar'] -match 'أحدث') 'errors: a newer-version backup says so'
        $eEnc = Get-BackupErrorMessage -Number 33111 -Message 'Cannot find server certificate with thumbprint' -Path 'z.Gen'
        Assert-True ($eEnc.Data['Ar'] -match 'مشفّرة') 'errors: an encrypted backup says it is encrypted'
        $eAcc = Get-BackupErrorMessage -Number 3201 -Message 'Cannot open backup device. Operating system error 5' -Path 'w.Gen'
        Assert-True ($eAcc.Data['Ar'] -match 'صلاحيات') 'errors: an unreadable file names the permission'
        $eSpace = Get-BackupErrorMessage -Number 3257 -Message 'There is insufficient disk space' -Path 'v.Gen'
        Assert-True ($eSpace.Data['Ar'] -match 'مساحة') 'errors: a full disk says so'
        $eOther = Get-BackupErrorMessage -Number 999 -Message 'something else entirely' -Path 'u.Gen'
        Assert-True ($eOther.Data['Ar'] -match '999') 'errors: an unmapped error still carries its number'
        Assert-True ((Get-StopText -ErrorRecord $eOther) -match '[\u0600-\u06FF]') 'errors: Get-StopText returns the Arabic sentence'
        Assert-True ((Get-StopText -ErrorRecord $eOther -English) -notmatch '[\u0600-\u06FF]') 'errors: Get-StopText -English returns the English one'
        $stop = New-MedKitStop -Ar 'توقف' -En 'stopped' -Code 42
        Assert-Equal 42 $stop.Data['Code'] 'errors: the stop carries its code'

        # the pre-flight block prints English for a code-page-437 console
        $fakeSel = [pscustomobject]@{
            Ok = $true
            Inventory = @([pscustomobject]@{ Kind = 'service'; DataSource = '.\SQLEXPRESS'; Version = '10.50.4000.0'; State = 'Running' })
            Sqlcmd = [pscustomobject]@{ Found = $true; Path = 'C:\x\sqlcmd.exe' }
            MessageAr = 'هيستخدم .\SQLEXPRESS'; MessageEn = 'Using .\SQLEXPRESS.'
        }
        $pf = Format-EnginePreflight -Selection $fakeSel
        Assert-True ($pf.Arabic -match 'فحص SQL Server') 'engine: pre-flight has an Arabic block'
        Assert-True ($pf.English -notmatch '[^\x00-\x7F]') 'engine: pre-flight console block is pure ASCII'

        Write-Host ''
        Write-Host ("{0} passed, {1} failed" -f $script:TestPassed, $script:TestFailed) -ForegroundColor $(if ($script:TestFailed -eq 0) { 'Green' } else { 'Red' })
        return $script:TestFailed
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
