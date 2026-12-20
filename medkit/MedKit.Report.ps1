# Digital Nerve Med Kit - manifest, Arabic report and read-me files

function Write-Manifest {
    param([pscustomobject]$Context, [string]$Path)
    $obj = [pscustomobject]@{
        medKitVersion = $script:MedKitVersion
        startedAt = $Context.StartedAt.ToString('s')
        finishedAt = (Get-Date).ToString('s')
        mode = $Context.Mode
        input = [pscustomobject]@{
            path = $Context.InputPath; sizeBytes = $Context.InputSize
            sha256 = $Context.InputSha; kind = $Context.InputKind; note = $Context.InputNote
        }
        database = [pscustomobject]@{
            instance = $Context.Instance; databaseName = $Context.DatabaseName
            engine = $Context.EngineVersion; auth = $Context.AuthMode
            kind = $Context.EngineKind; access = $Context.EngineAccess
        }
        sqlcmd = [pscustomobject]@{
            found = [bool]$Context.SqlcmdFound; path = [string]$Context.SqlcmdPath
            note = 'the export path talks to SQL Server through .NET; sqlcmd is reported, not required'
        }
        enginesOnMachine = @($Context.EngineInventory | ForEach-Object {
            [pscustomobject]@{ kind = $_.Kind; dataSource = $_.DataSource; version = $_.Version; state = $_.State }
        })
        counts = [pscustomobject]@{
            tables = $Context.Tables.Count; rows = $Context.TotalRows; outputFiles = $Context.OutputFiles
        }
        domains = @($Context.DomainSummary)
        tables = @($Context.TableIndex)
        skippedTables = @($Context.SkippedTables | ForEach-Object { [pscustomobject]@{ table = $_.Table; reason = $_.Reason } })
        fixes = @($Context.Fixes)
        warnings = @($Context.Warnings)
        arabic = [pscustomobject]@{ strategy = $Context.ArabicStrategy; columns = @($Context.ArabicColumns) }
        gate = [pscustomobject]@{
            verdict = $Context.GateVerdict
            importWritten = $Context.ImportWritten
            importNote = $Context.ImportNote
            rules = @($Context.GateResults | ForEach-Object { [pscustomobject]@{ id = $_.id; status = $_.status; affected = $_.affected } })
        }
    }
    $json = $obj | ConvertTo-Json -Depth 8
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($Path, $json, $enc)
}

function Write-ReportHtml {
    param([pscustomobject]$Context, [string]$Path)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8">')
    [void]$sb.AppendLine('<title>تقرير الميديكال كيت</title><style>')
    [void]$sb.AppendLine('body{font-family:"Segoe UI",Tahoma,Arial,sans-serif;background:#f6f7fb;color:#1b1f2a;margin:0;padding:24px}')
    [void]$sb.AppendLine('h1{font-size:22px;margin:0 0 4px}h2{font-size:17px;margin:28px 0 10px;border-right:4px solid #2f6fed;padding-right:10px}')
    [void]$sb.AppendLine('.card{background:#fff;border:1px solid #e3e6ef;border-radius:10px;padding:16px 18px;margin-bottom:14px}')
    [void]$sb.AppendLine('table{border-collapse:collapse;width:100%;font-size:13px}th,td{border:1px solid #e3e6ef;padding:6px 8px;text-align:right}')
    [void]$sb.AppendLine('th{background:#f0f3fa}.num{font-variant-numeric:tabular-nums}.ok{color:#12805c}.warn{color:#a35a00}.bad{color:#b42318}')
    [void]$sb.AppendLine('code{background:#f0f3fa;padding:1px 5px;border-radius:4px;font-size:12px}.muted{color:#66708a;font-size:12px}')
    [void]$sb.AppendLine('.ltr{direction:ltr;unicode-bidi:embed;display:inline-block;text-align:left}')
    [void]$sb.AppendLine('</style></head><body>')
    [void]$sb.AppendLine('<h1>الميديكال كيت - تقرير الاستخراج</h1>')
    [void]$sb.AppendLine("<div class='muted'>الإصدار $($script:MedKitVersion) &middot; $((Get-Date).ToString('yyyy-MM-dd HH:mm')) &middot; الوضع: $($Context.Mode)</div>")

    [void]$sb.AppendLine('<h2>بوابة الاستيراد قبل الاستيراد</h2>')
    if ($Context.GateResults -and @($Context.GateResults).Count -gt 0) {
        $vcls = switch ($Context.GateVerdict) { 'passed' { 'ok' } 'passed-with-warnings' { 'ok' } 'incomplete' { 'warn' } 'blocked' { 'bad' } default { '' } }
        $var = switch ($Context.GateVerdict) {
            'passed' { 'عدّت' }
            'passed-with-warnings' { 'عدّت بتحذيرات' }
            'incomplete' { 'ناقصة - فيه فحوصات ما اشتغلتش فميتقالش عليها عدّت' }
            'blocked' { 'متوقفة - فيه عيب قاتل' }
            default { [string]$Context.GateVerdict }
        }
        $nf = @($Context.GateResults | Where-Object { $_.severity -eq 'fatal' -and $_.status -eq 'fail' }).Count
        $nw = @($Context.GateResults | Where-Object { $_.status -eq 'warn' }).Count
        $nn = @($Context.GateResults | Where-Object { $_.status -eq 'not-checked' }).Count
        [void]$sb.AppendLine('<div class="card">')
        [void]$sb.AppendLine("<p class='$vcls'><b>الحكم: $var</b> &middot; عيوب قاتلة: $nf &middot; تحذيرات: $nw &middot; فحوصات ما اشتغلتش: $nn</p>")
        [void]$sb.AppendLine('<p class="muted">القاعدة الحاكمة: أي فحص مش قادر يشتغل بيطلع «لم يتم الفحص» وميتحسبش نجاح أبدًا. الحكم هنا فحص قبل الاستيراد، والحكم النهائي للبرنامج قبل الكتابة في الداتا.</p>')
        [void]$sb.AppendLine("<p class='muted'>$([System.Net.WebUtility]::HtmlEncode([string]$Context.ImportNote))</p>")
        [void]$sb.AppendLine('<table><tr><th>القاعدة</th><th>الحالة</th><th>متأثرة</th><th>السبب</th></tr>')
        foreach ($g in $Context.GateResults) {
            $cls = switch ($g.status) { 'pass' { 'ok' } 'fail' { 'bad' } 'warn' { 'warn' } default { 'warn' } }
            $txt = switch ($g.status) { 'pass' { 'سليم' } 'fail' { 'قاتل' } 'warn' { 'تحذير' } 'not-checked' { 'لم يتم الفحص' } default { $g.status } }
            [void]$sb.AppendLine("<tr><td><code class='ltr'>$($g.id)</code> $([System.Net.WebUtility]::HtmlEncode($g.title))</td><td class='$cls'>$txt</td><td class='num'>$($g.affected)</td><td>$([System.Net.WebUtility]::HtmlEncode([string]$g.reason))</td></tr>")
        }
        [void]$sb.AppendLine('</table></div>')
    } else {
        [void]$sb.AppendLine('<div class="card"><p class="muted">البوابة ما اشتغلتش في التشغيل ده.</p></div>')
    }

    [void]$sb.AppendLine('<h2>الملف اللي اتقرأ</h2><div class="card"><table>')
    [void]$sb.AppendLine("<tr><th>المسار</th><td><code class='ltr'>$([System.Net.WebUtility]::HtmlEncode($Context.InputPath))</code></td></tr>")
    $sizeText = if ($Context.InputSize -ge 1MB) { '{0:N1} ميجا' -f ($Context.InputSize / 1MB) } elseif ($Context.InputSize -gt 0) { '{0:N0} كيلوبايت' -f ($Context.InputSize / 1KB) } else { '—' }
    [void]$sb.AppendLine("<tr><th>الحجم</th><td class='num'>$sizeText</td></tr>")
    [void]$sb.AppendLine("<tr><th>البصمة SHA-256</th><td><code class='ltr'>$($Context.InputSha)</code></td></tr>")
    [void]$sb.AppendLine("<tr><th>النوع</th><td>$([System.Net.WebUtility]::HtmlEncode($Context.InputNote))</td></tr>")
    [void]$sb.AppendLine('</table></div>')

    [void]$sb.AppendLine('<h2>قاعدة البيانات</h2><div class="card"><table>')
    [void]$sb.AppendLine("<tr><th>السيرفر</th><td><code class='ltr'>$([System.Net.WebUtility]::HtmlEncode([string]$Context.Instance))</code></td></tr>")
    [void]$sb.AppendLine("<tr><th>الإصدار</th><td>$([System.Net.WebUtility]::HtmlEncode([string]$Context.EngineVersion))</td></tr>")
    [void]$sb.AppendLine("<tr><th>قاعدة مؤقتة</th><td><code class='ltr'>$([System.Net.WebUtility]::HtmlEncode([string]$Context.DatabaseName))</code></td></tr>")
    [void]$sb.AppendLine("<tr><th>الدخول</th><td>$([System.Net.WebUtility]::HtmlEncode([string]$Context.AuthMode))</td></tr>")
    [void]$sb.AppendLine('</table></div>')

    [void]$sb.AppendLine('<h2>الخلاصة</h2><div class="card"><table>')
    [void]$sb.AppendLine("<tr><th>عدد الجداول</th><td class='num'>$($Context.Tables.Count)</td></tr>")
    [void]$sb.AppendLine("<tr><th>إجمالي الصفوف</th><td class='num'>$($Context.TotalRows.ToString('N0'))</td></tr>")
    [void]$sb.AppendLine("<tr><th>عدد الملفات</th><td class='num'>$($Context.OutputFiles)</td></tr>")
    [void]$sb.AppendLine("<tr><th>طريقة فك العربي</th><td><code class='ltr'>$($Context.ArabicStrategy)</code></td></tr>")
    [void]$sb.AppendLine('</table></div>')

    [void]$sb.AppendLine('<h2>المجلدات</h2><div class="card"><table><tr><th>المجلد</th><th>الجداول</th><th>الصفوف</th></tr>')
    foreach ($d in $Context.DomainSummary) {
        [void]$sb.AppendLine("<tr><td>$([System.Net.WebUtility]::HtmlEncode($d.Folder))</td><td class='num'>$($d.Tables)</td><td class='num'>$($d.Rows.ToString('N0'))</td></tr>")
    }
    [void]$sb.AppendLine('</table></div>')

    if ($Context.Fixes.Count -gt 0) {
        [void]$sb.AppendLine('<h2>أعطال اتصلحت لوحدها</h2><div class="card"><ul>')
        foreach ($f in $Context.Fixes) { [void]$sb.AppendLine("<li class='ok'>$([System.Net.WebUtility]::HtmlEncode($f))</li>") }
        [void]$sb.AppendLine('</ul></div>')
    }
    if ($Context.Warnings.Count -gt 0) {
        [void]$sb.AppendLine('<h2>حاجات محتاجة نظرة</h2><div class="card"><ul>')
        foreach ($w in $Context.Warnings) { [void]$sb.AppendLine("<li class='warn'>$([System.Net.WebUtility]::HtmlEncode($w))</li>") }
        [void]$sb.AppendLine('</ul></div>')
    }

    [void]$sb.AppendLine('<h2>كل الجداول</h2><div class="card"><table><tr><th>الجدول</th><th>المجلد</th><th>الصفوف</th><th>الأعمدة</th></tr>')
    foreach ($t in ($Context.TableIndex | Sort-Object -Property Folder, Table)) {
        [void]$sb.AppendLine("<tr><td><code class='ltr'>$([System.Net.WebUtility]::HtmlEncode($t.Table))</code></td><td>$([System.Net.WebUtility]::HtmlEncode($t.Folder))</td><td class='num'>$($t.Rows)</td><td class='num'>$($t.Columns)</td></tr>")
    }
    [void]$sb.AppendLine('</table></div>')
    [void]$sb.AppendLine('</body></html>')

    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), $enc)
}

function Write-ReadMeAr {
    param([pscustomobject]$Context, [string]$Path)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('الميديكال كيت - استخراج بيانات بي-كونكت')
    [void]$sb.AppendLine('=====================================')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('الملف اللي اتقرأ:')
    [void]$sb.AppendLine("  $($Context.InputPath)")
    [void]$sb.AppendLine("  البصمة: $($Context.InputSha)")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("عدد الجداول: $($Context.Tables.Count)   إجمالي الصفوف: $($Context.TotalRows.ToString('N0'))")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('المجلدات:')
    foreach ($d in $Context.DomainSummary) {
        [void]$sb.AppendLine("  $($d.Folder)   ($($d.Tables) جدول، $($d.Rows.ToString('N0')) صف)")
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('كل الملفات CSV بترميز UTF-8 مع BOM، يعني بتفتح في إكسل بالعربي من غير ما تعمل أي حاجة.')
    [void]$sb.AppendLine('فهرس-الجداول.csv فيه كل جدول وراح فين وليه.')
    [void]$sb.AppendLine('manifest.json فيه البصمات والأعداد لكل حاجة.')
    [void]$sb.AppendLine('report.html التقرير الكامل بالعربي - افتحه في أي متصفح.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("بوابة الاستيراد: $($Context.GateVerdict)")
    [void]$sb.AppendLine('  التقرير الكامل في مجلد 00-بوابة-الاستيراد، والنتيجة الآلية في gate-results.json.')
    [void]$sb.AppendLine('  مجلد import اتكتب: ' + $(if ($Context.ImportWritten) { 'أيوه' } else { 'لأ' }))
    [void]$sb.AppendLine('  حكم بوابة البرنامج هو الحكم النهائي لو اختلف مع الميديكال كيت.')
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), $enc)
}
