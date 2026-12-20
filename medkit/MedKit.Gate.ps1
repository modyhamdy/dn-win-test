# Digital Nerve Med Kit - import gate (GATE-01 .. GATE-10)
# One rule list, fixed ids and order, shared with the program's gate.
# Governing rule: a check that cannot run reports "لم يتم الفحص" and never counts as a pass.

$script:GateTolerance = 0.01

$script:GateRules = @(
    [pscustomobject]@{ Id = 'GATE-01'; Severity = 'fatal'; Title = 'إجمالي الفاتورة مش مطابق لمجموع سطورها' }
    [pscustomobject]@{ Id = 'GATE-02'; Severity = 'warning'; Title = 'الخصم مش متسجل أو مش مطابق للفرق بين الإجمالي والصافي' }
    [pscustomobject]@{ Id = 'GATE-03'; Severity = 'fatal'; Title = 'فاتورة أصنافها بفلوس وإجماليها صفر' }
    [pscustomobject]@{ Id = 'GATE-04'; Severity = 'fatal'; Title = 'المدفوع مش مطابق للإجمالي' }
    [pscustomobject]@{ Id = 'GATE-05'; Severity = 'warning'; Title = 'أرصدة العملاء والموردين مش مطابقة لحركاتهم' }
    [pscustomobject]@{ Id = 'GATE-06'; Severity = 'fatal'; Title = 'طريقة دفع معروفة من غير خزنة' }
    [pscustomobject]@{ Id = 'GATE-07'; Severity = 'fatal'; Title = 'تاريخ مستقبلي أو تاريخ مش مقروء' }
    [pscustomobject]@{ Id = 'GATE-08'; Severity = 'warning'; Title = 'سطر بيشاور على تشغيلة مش موجودة' }
    [pscustomobject]@{ Id = 'GATE-09'; Severity = 'fatal'; Title = 'سعر أو كمية مش رقم موجب' }
    [pscustomobject]@{ Id = 'GATE-10'; Severity = 'warning'; Title = 'المرتجعات مش مغطاة بسطورها' }
)

# table name candidates, from the B-Connect names recorded in the 7 Dec migration
$script:GateTables = @{
    Invoice      = @('sales_trans_h', 'sales_trans', 'sales_hdr', 'invoice_h')
    InvoiceLine  = @('sales_trans_d', 'sales_det', 'invoice_d')
    Payment      = @('sales_trans_payment', 'sales_payment', 'payment')
    Batch        = @('item_class_store', 'item_class', 'batch')
    Customer     = @('customer', 'customers', 'client')
    Vendor       = @('vendor', 'vendors', 'supplier')
    ReturnHeader = @('item_back_h', 'sales_return_h', 'return_h')
    ReturnLine   = @('item_back_d', 'sales_return_d', 'return_d')
}

# logical field -> column name candidates
$script:GateFields = @{
    InvId    = @('bill_no', 'trans_no', 'invoice_no', 'inv_no', 'bill_id', 'serial', 'doc_no')
    InvDate  = @('bill_date', 'trans_date', 'inv_date', 'invoice_date', 'date')
    Gross    = @('total_bill', 'total_gross', 'gross', 'total_before_disc')
    Net      = @('total_bill_net', 'total_net', 'net', 'total')
    Discount = @('total_des_mon', 'total_discount', 'discount', 'disc')
    CustCode = @('cust_code', 'customer_code', 'client_code', 'acc_code', 'cust_id')
    PayType  = @('pay_type', 'pay_method', 'payment_type', 'pay', 'pay_kind')
    Sink     = @('safe_id', 'box_id', 'cash_id', 'treasury_id', 'khazna_id', 'sink_id')
    Paid     = @('paid', 'total_paid', 'paid_amount', 'amount_paid')
    Amount   = @('amount', 'value', 'paid', 'total')
    ItemCode = @('itm_code', 'item_code', 'code', 'item_id')
    Qty      = @('qty', 'quantity', 'itm_qty', 'amount', 'qty1')
    Price    = @('price', 'unit_price', 'itm_price', 'sell_price', 'price1')
    BatchRef = @('class_id', 'batch_id', 'itm_class_id', 'store_class', 'class_no')
    BatchId  = @('class_id', 'batch_id', 'id', 'class_no')
    Expiry   = @('itm_expiry_date', 'expiry_date', 'exp_date', 'expiry')
    BalCode  = @('code', 'cust_code', 'supp_code', 'acc_code', 'id')
    Balance  = @('balance', 'bal', 'credit', 'debit', 'current_balance')
    RetId    = @('back_no', 'trans_no', 'return_no', 'bill_no', 'doc_no')
    RetTotal = @('total_bill', 'total_bill_net', 'total', 'net')
}

# An empty cell and a real zero must not collapse into the same value: that is
# exactly how the importer lost track of 19,180 discounted invoices.
function ConvertTo-GateNumber {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [double] -or $Value -is [int] -or $Value -is [decimal]) { return [double]$Value }
    $s = ([string]$Value).Trim()
    if ($s -eq '') { return $null }
    # Arabic-Indic and Persian digits, in case a text column carries them
    $s = [regex]::Replace($s, '[\u0660-\u0669]', { param($m) [string]([int][char]$m.Value - 0x0660) })
    $s = [regex]::Replace($s, '[\u06F0-\u06F9]', { param($m) [string]([int][char]$m.Value - 0x06F0) })
    if ($s.Contains(',') -and $s.Contains('.')) { $s = $s -replace ',', '' }
    elseif ($s.Contains(',')) { $s = $s -replace ',', '.' }
    $out = 0.0
    if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$out)) { return $out }
    return $null
}

function Resolve-GateColumn {
    param([string[]]$Columns, [string[]]$Candidates)
    if (-not $Columns) { return $null }
    foreach ($c in $Candidates) {
        $hit = $Columns | Where-Object { $_ -eq $c } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    foreach ($c in $Candidates) {
        $hit = $Columns | Where-Object { $_.ToLowerInvariant() -like "*$c*" } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

function Find-GateTable {
    param([object[]]$Tables, [string[]]$Candidates)
    foreach ($c in $Candidates) {
        $hit = $Tables | Where-Object { $_.Name.ToLowerInvariant() -eq $c } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    foreach ($c in $Candidates) {
        $hit = $Tables | Where-Object { $_.Name.ToLowerInvariant() -like "*$c*" } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

# Load one table restricted to the columns the gate needs, keyed by logical field.
function Load-GateTable {
    param([pscustomobject]$Provider, [object]$Table, [hashtable]$FieldMap)
    $result = [pscustomobject]@{ Found = $false; Table = $null; Columns = @{}; Rows = @(); Missing = @() }
    if (-not $Table) { return $result }
    $cols = @(Get-ProviderColumns -Provider $Provider -Schema $Table.Schema -Table $Table.Name)
    $resolved = @{}
    $missing = New-Object System.Collections.ArrayList
    foreach ($field in $FieldMap.Keys) {
        $col = Resolve-GateColumn -Columns $cols -Candidates $FieldMap[$field]
        if ($col) { $resolved[$field] = $col } else { [void]$missing.Add($field) }
    }
    $result.Found = $true
    $result.Table = $Table.Name
    $result.Columns = $resolved
    $result.Missing = @($missing)
    if ($resolved.Count -eq 0) { return $result }

    $select = ($resolved.Values | Select-Object -Unique | ForEach-Object { "[$_]" }) -join ', '
    $rows = @()
    if ($Provider.Kind -eq 'sim') {
        $t = $Provider.Tables | Where-Object { $_.Name -eq $Table.Name } | Select-Object -First 1
        $idx = @{}
        for ($i = 0; $i -lt $t.Columns.Count; $i++) { $idx[$t.Columns[$i]] = $i }
        $rows = foreach ($r in $t.Rows) {
            $o = [ordered]@{}
            foreach ($f in $resolved.Keys) { $o[$f] = $r[$idx[$resolved[$f]]] }
            [pscustomobject]$o
        }
    } else {
        $data = Invoke-SqlReader -Provider $Provider -Query "SELECT $select FROM [$($Table.Schema)].[$($Table.Name)]" -Timeout 0
        $nameIdx = @{}
        for ($i = 0; $i -lt $data.Columns.Count; $i++) { $nameIdx[$data.Columns[$i]] = $i }
        $rows = foreach ($r in $data.Rows) {
            $o = [ordered]@{}
            foreach ($f in $resolved.Keys) { $o[$f] = $r[$nameIdx[$resolved[$f]]] }
            [pscustomobject]$o
        }
    }
    $result.Rows = @($rows)
    return $result
}

function New-GateResult {
    param([string]$Id)
    $rule = $script:GateRules | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    return [pscustomobject]@{
        id = $rule.Id; severity = $rule.Severity; title = $rule.Title
        status = 'pass'; checked = 0; affected = 0; amount = 0.0
        reason = ''; samples = (New-Object System.Collections.ArrayList); repair = $null
    }
}

function Set-GateNotChecked {
    param($Result, [string]$Reason)
    $Result.status = 'not-checked'
    $Result.reason = $Reason
}

function Invoke-GateChecks {
    param([pscustomobject]$Provider, [System.Collections.ArrayList]$Fixes)

    $tables = @(Get-ProviderTables -Provider $Provider)
    $tInv = Find-GateTable -Tables $tables -Candidates $script:GateTables.Invoice
    $tLine = Find-GateTable -Tables $tables -Candidates $script:GateTables.InvoiceLine
    $tPay = Find-GateTable -Tables $tables -Candidates $script:GateTables.Payment
    $tBatch = Find-GateTable -Tables $tables -Candidates $script:GateTables.Batch
    $tCust = Find-GateTable -Tables $tables -Candidates $script:GateTables.Customer
    $tVend = Find-GateTable -Tables $tables -Candidates $script:GateTables.Vendor
    $tRetH = Find-GateTable -Tables $tables -Candidates $script:GateTables.ReturnHeader
    $tRetL = Find-GateTable -Tables $tables -Candidates $script:GateTables.ReturnLine

    $inv = Load-GateTable -Provider $Provider -Table $tInv -FieldMap @{
        InvId = $script:GateFields.InvId; InvDate = $script:GateFields.InvDate
        Gross = $script:GateFields.Gross; Net = $script:GateFields.Net
        Discount = $script:GateFields.Discount; CustCode = $script:GateFields.CustCode
        PayType = $script:GateFields.PayType; Sink = $script:GateFields.Sink
    }
    $line = Load-GateTable -Provider $Provider -Table $tLine -FieldMap @{
        InvId = $script:GateFields.InvId; ItemCode = $script:GateFields.ItemCode
        Qty = $script:GateFields.Qty; Price = $script:GateFields.Price
        BatchRef = $script:GateFields.BatchRef
    }
    $pay = Load-GateTable -Provider $Provider -Table $tPay -FieldMap @{
        InvId = $script:GateFields.InvId; Amount = $script:GateFields.Amount
        PayType = $script:GateFields.PayType; Sink = $script:GateFields.Sink
    }
    $batch = Load-GateTable -Provider $Provider -Table $tBatch -FieldMap @{
        BatchId = $script:GateFields.BatchId; Expiry = $script:GateFields.Expiry
    }
    $cust = Load-GateTable -Provider $Provider -Table $tCust -FieldMap @{
        BalCode = $script:GateFields.BalCode; Balance = $script:GateFields.Balance
    }
    $vend = Load-GateTable -Provider $Provider -Table $tVend -FieldMap @{
        BalCode = $script:GateFields.BalCode; Balance = $script:GateFields.Balance
    }
    $retH = Load-GateTable -Provider $Provider -Table $tRetH -FieldMap @{
        RetId = $script:GateFields.RetId; RetTotal = $script:GateFields.RetTotal
    }
    $retL = Load-GateTable -Provider $Provider -Table $tRetL -FieldMap @{
        RetId = $script:GateFields.RetId; Qty = $script:GateFields.Qty; Price = $script:GateFields.Price
    }

    $tol = $script:GateTolerance
    $results = New-Object System.Collections.ArrayList
    $discountFix = @{}
    $linesByInv = @{}
    foreach ($l in $line.Rows) {
        $k = [string]$l.InvId
        if (-not $linesByInv.ContainsKey($k)) { $linesByInv[$k] = New-Object System.Collections.ArrayList }
        [void]$linesByInv[$k].Add($l)
    }
    $payByInv = @{}
    foreach ($p in $pay.Rows) {
        $k = [string]$p.InvId
        if (-not $payByInv.ContainsKey($k)) { $payByInv[$k] = New-Object System.Collections.ArrayList }
        [void]$payByInv[$k].Add($p)
    }

    # ---- GATE-01: invoice total vs sum of its lines ----------------------
    $r = New-GateResult 'GATE-01'
    if (-not $inv.Found -or -not $line.Found -or -not $inv.Columns.ContainsKey('Gross') -or -not $line.Columns.ContainsKey('Qty')) {
        Set-GateNotChecked $r 'محتاج جدول الفواتير وجدول السطور وأعمدة الإجمالي والكمية. مش موجودين في المصدر اللي اتقرأ.'
    } else {
        foreach ($i in $inv.Rows) {
            $r.checked++
            $gross = ConvertTo-GateNumber $i.Gross
            if ($null -eq $gross) { continue }
            $key = [string]$i.InvId
            if (-not $linesByInv.ContainsKey($key)) { continue }
            $sum = 0.0; $ok = $true
            foreach ($l in $linesByInv[$key]) {
                $q = ConvertTo-GateNumber $l.Qty; $p = ConvertTo-GateNumber $l.Price
                if ($null -eq $q -or $null -eq $p) { $ok = $false; break }
                $sum += ($q * $p)
            }
            if (-not $ok) { continue }
            $diff = [Math]::Abs($gross - $sum)
            if ($diff -gt $tol) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $key : الإجمالي $gross والمجموع $([Math]::Round($sum,2)) فرق $([Math]::Round($diff,2))") }
            }
        }
        if ($r.affected -gt 0) { $r.status = 'fail'; $r.reason = "$($r.affected) فاتورة من $($r.checked) الإجمالي فيها مش مطابق لمجموع سطورها." }
    }
    [void]$results.Add($r)

    # ---- GATE-02: discount not recorded / not matching gross - net -------
    $r = New-GateResult 'GATE-02'
    if (-not $inv.Found -or -not $inv.Columns.ContainsKey('Gross') -or -not $inv.Columns.ContainsKey('Net')) {
        Set-GateNotChecked $r 'محتاج عمودي الإجمالي قبل الخصم والصافي في جدول الفواتير.'
    } else {
        $repaired = 0; $amount = 0.0
        $hasDisc = $inv.Columns.ContainsKey('Discount')
        foreach ($i in $inv.Rows) {
            $r.checked++
            $gross = ConvertTo-GateNumber $i.Gross; $net = ConvertTo-GateNumber $i.Net
            if ($null -eq $gross -or $null -eq $net) { continue }
            $implied = [Math]::Round($gross - $net, 2)
            if ($implied -le $tol) { continue }
            $stored = if ($hasDisc) { ConvertTo-GateNumber $i.Discount } else { $null }
            if ($null -eq $stored -or [Math]::Abs($stored - $implied) -gt $tol) {
                $repaired++
                $amount += $implied
                $discountFix[[string]$i.InvId] = $implied
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $($i.InvId) : الخصم المسجل $(if ($null -eq $stored) { 'فاضي' } else { $stored }) والفرق بيقول $implied") }
            }
        }
        $r.affected = $repaired
        $r.amount = [Math]::Round($amount, 2)
        if ($repaired -gt 0) {
            $r.status = 'warn'
            $r.reason = "$repaired فاتورة الخصم فيها مش متسجل أو مش مطابق. الفرق الكلي $($r.amount)."
            $r.repair = "الفرق بين الإجمالي والصافي اتكتب في عمود الخصم في مجلد import."
            [void]$Fixes.Add("GATE-02: filled the discount column on $repaired invoices, total $($r.amount).")
        }
    }
    [void]$results.Add($r)

    # ---- GATE-03: priced lines but zero total ----------------------------
    $r = New-GateResult 'GATE-03'
    if (-not $inv.Found -or -not $line.Found -or -not $inv.Columns.ContainsKey('Net')) {
        Set-GateNotChecked $r 'محتاج صافي الفاتورة وسطورها.'
    } else {
        foreach ($i in $inv.Rows) {
            $r.checked++
            $net = ConvertTo-GateNumber $i.Net
            if ($null -eq $net -or [Math]::Abs($net) -gt $tol) { continue }
            $key = [string]$i.InvId
            if (-not $linesByInv.ContainsKey($key)) { continue }
            $sum = 0.0
            foreach ($l in $linesByInv[$key]) {
                $q = ConvertTo-GateNumber $l.Qty; $p = ConvertTo-GateNumber $l.Price
                if ($null -ne $q -and $null -ne $p) { $sum += ($q * $p) }
            }
            if ($sum -gt $tol) {
                $r.affected++
                $r.amount += $sum
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $key : الصافي صفر وسطورها $([Math]::Round($sum,2))") }
            }
        }
        $r.amount = [Math]::Round($r.amount, 2)
        if ($r.affected -gt 0) { $r.status = 'fail'; $r.reason = "$($r.affected) فاتورة أصنافها بفلوس وصافيها صفر، بإجمالي $($r.amount)." }
    }
    [void]$results.Add($r)

    # ---- GATE-04: paid vs total -----------------------------------------
    $r = New-GateResult 'GATE-04'
    $hasPaidCol = $inv.Columns.ContainsKey('Paid')
    $hasPayTable = $pay.Found -and $pay.Columns.ContainsKey('Amount')
    if (-not $inv.Found -or -not $inv.Columns.ContainsKey('Net') -or (-not $hasPaidCol -and -not $hasPayTable)) {
        Set-GateNotChecked $r 'محتاج صافي الفاتورة وعمود المدفوع أو جدول المدفوعات مرتبط برقم الفاتورة.'
    } else {
        foreach ($i in $inv.Rows) {
            $r.checked++
            $net = ConvertTo-GateNumber $i.Net
            if ($null -eq $net) { continue }
            $paid = $null
            if ($hasPaidCol) {
                $paid = ConvertTo-GateNumber $i.Paid
            } elseif ($hasPayTable) {
                $key = [string]$i.InvId
                $sum = 0.0; $found = $false
                if ($payByInv.ContainsKey($key)) { foreach ($p in $payByInv[$key]) { $v = ConvertTo-GateNumber $p.Amount; if ($null -ne $v) { $sum += $v; $found = $true } } }
                if ($found) { $paid = $sum }
            }
            if ($null -eq $paid) { continue }
            if ([Math]::Abs($paid - $net) -gt $tol) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $($i.InvId) : مدفوع $paid وصافي $net") }
            }
        }
        if ($r.affected -gt 0) { $r.status = 'fail'; $r.reason = "$($r.affected) فاتورة المدفوع فيها مش مطابق للإجمالي." }
    }
    [void]$results.Add($r)

    # ---- GATE-05: balances vs movements ---------------------------------
    $r = New-GateResult 'GATE-05'
    if (-not $cust.Found -or -not $cust.Columns.ContainsKey('Balance') -or -not $inv.Columns.ContainsKey('CustCode') -or -not $inv.Columns.ContainsKey('Net')) {
        Set-GateNotChecked $r 'محتاج رصيد العميل في جدول العملاء وربط الفواتير بالعميل. مش متاح كامل في المصدر اللي اتقرأ.'
    } else {
        $byCust = @{}
        foreach ($i in $inv.Rows) {
            $code = [string]$i.CustCode
            if ([string]::IsNullOrWhiteSpace($code)) { continue }
            $net = ConvertTo-GateNumber $i.Net
            if ($null -eq $net) { continue }
            if (-not $byCust.ContainsKey($code)) { $byCust[$code] = 0.0 }
            $byCust[$code] += $net
        }
        if ($pay.Found -and $pay.Columns.ContainsKey('Amount') -and $inv.Columns.ContainsKey('CustCode')) {
            $invCust = @{}
            foreach ($i in $inv.Rows) { $invCust[[string]$i.InvId] = [string]$i.CustCode }
            foreach ($p in $pay.Rows) {
                $code = $invCust[[string]$p.InvId]
                if (-not $code) { continue }
                $v = ConvertTo-GateNumber $p.Amount
                if ($null -eq $v) { continue }
                if (-not $byCust.ContainsKey($code)) { $byCust[$code] = 0.0 }
                $byCust[$code] -= $v
            }
        }
        foreach ($c in $cust.Rows) {
            $r.checked++
            $code = [string]$c.BalCode
            $bal = ConvertTo-GateNumber $c.Balance
            if ($null -eq $bal) { continue }
            if (-not $byCust.ContainsKey($code)) { continue }
            $diff = [Math]::Abs($bal - $byCust[$code])
            if ($diff -gt $tol) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("عميل $code : الرصيد المسجل $bal وحركاته $([Math]::Round($byCust[$code],2))") }
            }
        }
        if ($r.affected -gt 0) { $r.status = 'warn'; $r.reason = "$($r.affected) عميل رصيده مش مطابق لحركاته. الفحص على الفواتير والمدفوعات بس، من غير الأرصدة الافتتاحية." }
    }
    [void]$results.Add($r)

    # ---- GATE-06: known payment method without a sink --------------------
    $r = New-GateResult 'GATE-06'
    $src = if ($pay.Found -and $pay.Columns.ContainsKey('PayType')) { $pay } elseif ($inv.Columns.ContainsKey('PayType')) { $inv } else { $null }
    if (-not $src) {
        Set-GateNotChecked $r 'محتاج عمود طريقة الدفع.'
    } elseif (-not $src.Columns.ContainsKey('Sink')) {
        Set-GateNotChecked $r 'طريقة الدفع موجودة، لكن مفيش عمود خزنة (sink) في المصدر اللي اتقرأ. محتاج تأكيد اسم العمود على الملف الحقيقي.'
    } else {
        foreach ($row in $src.Rows) {
            $r.checked++
            $m = [string]$row.PayType
            if ([string]::IsNullOrWhiteSpace($m)) { continue }
            if ([string]::IsNullOrWhiteSpace([string]$row.Sink)) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("سداد بطريقة '$m' من غير خزنة، فاتورة $($row.InvId)") }
            }
        }
        if ($r.affected -gt 0) { $r.status = 'fail'; $r.reason = "$($r.affected) سطر طريقة دفعه معروفة ومفيش خزنة مربوطة بيه." }
    }
    [void]$results.Add($r)

    # ---- GATE-07: future or unreadable dates ----------------------------
    $r = New-GateResult 'GATE-07'
    if (-not $inv.Found -or -not $inv.Columns.ContainsKey('InvDate')) {
        Set-GateNotChecked $r 'محتاج عمود تاريخ الفاتورة.'
    } else {
        $limit = (Get-Date).Date.AddDays(1)
        foreach ($i in $inv.Rows) {
            $r.checked++
            $raw = $i.InvDate
            if ($null -eq $raw -or ([string]$raw).Trim() -eq '') {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $($i.InvId) : تاريخ فاضي") }
                continue
            }
            $dt = [datetime]::MinValue
            $parsed = $false
            if ($raw -is [datetime]) { $dt = $raw; $parsed = $true }
            else { $parsed = [datetime]::TryParse([string]$raw, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$dt) }
            if (-not $parsed) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $($i.InvId) : تاريخ مش مقروء '$raw'") }
                continue
            }
            if ($dt.Date -gt $limit) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $($i.InvId) : تاريخ مستقبلي $($dt.ToString('yyyy-MM-dd'))") }
            }
        }
        if ($r.affected -gt 0) { $r.status = 'fail'; $r.reason = "$($r.affected) فاتورة بتاريخ مستقبلي أو مش مقروء." }
    }
    [void]$results.Add($r)

    # ---- GATE-08: line pointing at a missing batch ----------------------
    $r = New-GateResult 'GATE-08'
    if (-not $line.Found -or -not $line.Columns.ContainsKey('BatchRef')) {
        Set-GateNotChecked $r 'محتاج عمود التشغيلة في سطور الفواتير.'
    } elseif (-not $batch.Found -or -not $batch.Columns.ContainsKey('BatchId')) {
        Set-GateNotChecked $r 'محتاج جدول التشغيلات (item_class_store) بأرقام التشغيلة.'
    } else {
        $ids = @{}
        foreach ($b in $batch.Rows) { $ids[[string]$b.BatchId] = $true }
        foreach ($l in $line.Rows) {
            $r.checked++
            $ref = [string]$l.BatchRef
            if ([string]::IsNullOrWhiteSpace($ref)) { continue }
            if (-not $ids.ContainsKey($ref)) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $($l.InvId) : الصنف $($l.ItemCode) بيشاور على تشغيلة $ref مش موجودة") }
            }
        }
        if ($r.affected -gt 0) { $r.status = 'warn'; $r.reason = "$($r.affected) سطر بيشاور على تشغيلة مش موجودة في جدول التشغيلات." }
    }
    [void]$results.Add($r)

    # ---- GATE-09: price or quantity not a positive number ---------------
    $r = New-GateResult 'GATE-09'
    if (-not $line.Found -or -not $line.Columns.ContainsKey('Qty') -or -not $line.Columns.ContainsKey('Price')) {
        Set-GateNotChecked $r 'محتاج الكمية والسعر في سطور الفواتير.'
    } else {
        $zeroPrice = 0
        foreach ($l in $line.Rows) {
            $r.checked++
            $q = ConvertTo-GateNumber $l.Qty; $p = ConvertTo-GateNumber $l.Price
            $bad = $false; $why = ''
            if ($null -eq $q -or $q -le 0) { $bad = $true; $why = "كمية غير موجبة ($($l.Qty))" }
            elseif ($null -eq $p -or $p -lt 0) { $bad = $true; $why = "سعر غير موجب ($($l.Price))" }
            elseif ($p -eq 0) { $bad = $true; $zeroPrice++; $why = 'سعر صفر' }
            if ($bad) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("فاتورة $($l.InvId) صنف $($l.ItemCode) : $why") }
            }
        }
        if ($r.affected -gt 0) {
            $r.status = 'fail'
            $r.reason = "$($r.affected) سطر بسعر أو كمية مش رقم موجب" + $(if ($zeroPrice -gt 0) { "، منهم $zeroPrice بسعر صفر (لو دي أصناف بونص قول إنها مقبولة)" } else { '' }) + '.'
        }
    }
    [void]$results.Add($r)

    # ---- GATE-10: returns not covered by their lines --------------------
    $r = New-GateResult 'GATE-10'
    if (-not $retH.Found) {
        Set-GateNotChecked $r 'مفيش جدول مرتجعات في المصدر اللي اتقرأ.'
    } elseif (-not $retL.Found) {
        Set-GateNotChecked $r 'فيه جدول مرتجعات من غير جدول سطور، فمينفعش أتأكد إن كل مرتجع مغطى.'
    } else {
        $byRet = @{}
        foreach ($l in $retL.Rows) {
            $k = [string]$l.RetId
            if (-not $byRet.ContainsKey($k)) { $byRet[$k] = 0.0 }
            $q = ConvertTo-GateNumber $l.Qty; $p = ConvertTo-GateNumber $l.Price
            if ($null -ne $q -and $null -ne $p) { $byRet[$k] += ($q * $p) }
        }
        foreach ($h in $retH.Rows) {
            $r.checked++
            $total = ConvertTo-GateNumber $h.RetTotal
            if ($null -eq $total) { continue }
            $key = [string]$h.RetId
            $sum = if ($byRet.ContainsKey($key)) { $byRet[$key] } else { 0.0 }
            if ([Math]::Abs($total - $sum) -gt $tol) {
                $r.affected++
                if ($r.samples.Count -lt 10) { [void]$r.samples.Add("مرتجع $key : الإجمالي $total وسطوره $([Math]::Round($sum,2))") }
            }
        }
        if ($r.affected -gt 0) { $r.status = 'warn'; $r.reason = "$($r.affected) مرتجع إجماليه مش مغطى بسطوره." }
    }
    [void]$results.Add($r)

    return [pscustomobject]@{
        Results = $results
        DiscountFix = $discountFix
        InvoiceTable = $(if ($tInv) { $tInv.Name } else { $null })
        InvIdColumn = $(if ($inv.Columns.ContainsKey('InvId')) { $inv.Columns['InvId'] } else { $null })
        DiscountColumn = $(if ($inv.Columns.ContainsKey('Discount')) { $inv.Columns['Discount'] } else { $null })
        Tables = @(@($tInv, $tLine, $tPay, $tBatch, $tCust, $tVend, $tRetH, $tRetL) |
            Where-Object { $_ -ne $null } | ForEach-Object { $_.Name } | Select-Object -Unique)
    }
}

# The verdict follows the governing rule: a rule that could not run is not a pass,
# so a run with any not-checked rule can never come out as passed. It comes out as
# incomplete, and only an explicit -Force lets the import folder be written anyway.
function Get-GateVerdict {
    param([object[]]$Results)
    $fatal = @($Results | Where-Object { $_.severity -eq 'fatal' -and $_.status -eq 'fail' })
    $warn = @($Results | Where-Object { $_.status -eq 'warn' })
    $notChecked = @($Results | Where-Object { $_.status -eq 'not-checked' })
    if ($fatal.Count -gt 0) { return 'blocked' }
    if ($notChecked.Count -gt 0) { return 'incomplete' }
    if ($warn.Count -gt 0) { return 'passed-with-warnings' }
    return 'passed'
}

# True only when the import folder may be written without -Force.
function Test-GateClearsImport {
    param([string]$Verdict)
    return ($Verdict -eq 'passed' -or $Verdict -eq 'passed-with-warnings')
}

function Write-GateResults {
    param(
        [object[]]$Results, [string]$OutDir, [string]$SourceKind,
        [string]$Instance, [string]$DatabaseName, [switch]$Force, [string]$Verdict
    )
    $fatal = @($Results | Where-Object { $_.severity -eq 'fatal' -and $_.status -eq 'fail' })
    $warn = @($Results | Where-Object { $_.status -eq 'warn' })
    $notChecked = @($Results | Where-Object { $_.status -eq 'not-checked' })
    $obj = [pscustomobject]@{
        gateVersion = $script:MedKitVersion
        generatedAt = (Get-Date).ToString('s')
        source = [pscustomobject]@{ kind = $SourceKind; instance = $Instance; database = $DatabaseName }
        tolerance = $script:GateTolerance
        verdict = $Verdict
        counts = [pscustomobject]@{ fatal = $fatal.Count; warnings = $warn.Count; notChecked = $notChecked.Count; rules = $Results.Count }
        importAllowed = (Test-GateClearsImport $Verdict)
        importWritten = ((Test-GateClearsImport $Verdict) -or [bool]$Force)
        force = [pscustomobject]@{
            used = [bool]$Force
            waivedFatal = $(if ($Force) { $fatal.Count } else { 0 })
            waivedNotChecked = $(if ($Force) { $notChecked.Count } else { 0 })
        }
        rules = @($Results | ForEach-Object {
            [pscustomobject]@{
                id = $_.id; severity = $_.severity; title = $_.title; status = $_.status
                checkedRows = $_.checked; affected = $_.affected; amount = $_.amount
                reason = $_.reason; repair = $_.repair; samples = @($_.samples)
            }
        })
    }
    # no BOM: this file is meant to be diffed and read by other tools
    $enc = New-Object System.Text.UTF8Encoding($false)
    $path = Join-Path $OutDir 'gate-results.json'
    [System.IO.File]::WriteAllText($path, ($obj | ConvertTo-Json -Depth 8), $enc)
    return $obj
}

function Write-GateFolder {
    param([object[]]$Results, [string]$OutDir, [string]$Verdict, [switch]$Force)
    $dir = Join-Path $OutDir '00-بوابة-الاستيراد'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('بوابة الاستيراد - نتيجة الفحص قبل الاستيراد')
    [void]$lines.Add('=============================================')
    [void]$lines.Add('')
    [void]$lines.Add('القاعدة الحاكمة: أي فحص مش قادر يشتغل بيطلع "لم يتم الفحص" وميتحسبش نجاح أبدًا.')
    [void]$lines.Add('حكم البوابة هنا فحص قبل الاستيراد. الحكم النهائي للبرنامج قبل الكتابة في الداتا.')
    [void]$lines.Add('')
    $verdictAr = switch ($Verdict) {
        'passed' { 'عدّت' }
        'passed-with-warnings' { 'عدّت بتحذيرات' }
        'incomplete' { 'ناقصة - فيه فحوصات ما اشتغلتش فمينفعش تتقال عدّت' }
        'blocked' { 'متوقفة - فيه عيب قاتل' }
        default { $Verdict }
    }
    [void]$lines.Add("الحكم: $Verdict  ($verdictAr)")
    if ($Force) {
        $nf = @($Results | Where-Object { $_.severity -eq 'fatal' -and $_.status -eq 'fail' }).Count
        $nn = @($Results | Where-Object { $_.status -eq 'not-checked' }).Count
        [void]$lines.Add("اتشغّل بخيار -Force: عدّى $nf عيب قاتل و $nn فحص ما اشتغلش، والعدد مسجل في gate-results.json.")
    } elseif (-not (Test-GateClearsImport $Verdict)) {
        [void]$lines.Add('مجلد import ماتكتبش. الملفات اللي فوق للتشخيص بس، ومفيش ملف استيراد جاهز.')
    }
    [void]$lines.Add('')
    foreach ($r in $Results) {
        $tag = switch ($r.status) { 'pass' { 'سليم' } 'fail' { 'قاتل' } 'warn' { 'تحذير' } 'not-checked' { 'لم يتم الفحص' } default { $r.status } }
        [void]$lines.Add("$($r.id) [$tag] $($r.title)")
        if ($r.reason) { [void]$lines.Add("    $($r.reason)") }
        if ($r.repair) { [void]$lines.Add("    إصلاح: $($r.repair)") }
        foreach ($s in $r.samples) { [void]$lines.Add("    - $s") }
        [void]$lines.Add('')
    }
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText((Join-Path $dir 'نتيجة-البوابة.txt'), ($lines -join "`r`n"), $enc)

    $rows = New-Object System.Collections.ArrayList
    foreach ($r in $Results) {
        [void]$rows.Add(@($r.id, $r.severity, $r.status, $r.checked, $r.affected, $r.amount, $r.reason))
    }
    Write-CsvFile -Path (Join-Path $dir 'قواعد-البوابة.csv') `
        -Columns @('القاعدة', 'النوع', 'الحالة', 'صفوف مفحوصة', 'متأثرة', 'المبلغ', 'السبب') -Rows @($rows)
    return $dir
}

# Builds the import/ folder the program reads. Written only when the gate did not
# block, or when the operator forced it. The invoice file gets the GATE-02 repair
# applied (discount written where the source left it empty), because the importer
# cannot tell an empty discount from a real zero.
function New-ImportBundle {
    param([string]$OutDir, [object[]]$Index, [object]$Gate, [switch]$Force)

    $dir = Join-Path $OutDir 'import'
    if (Test-Path $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null

    $wanted = @($Gate.Tables)
    $copied = 0
    $repairedRows = 0
    foreach ($idx in $Index) {
        if ($wanted -notcontains $idx.Table) { continue }
        $src = $idx.File
        if (-not $src -or -not (Test-Path -LiteralPath $src)) { $src = Join-Path $OutDir $idx.RelativePath }
        if (-not (Test-Path -LiteralPath $src)) { continue }
        $dst = Join-Path $dir ([System.IO.Path]::GetFileName($src))

        if ($Gate.DiscountFix.Count -gt 0 -and $idx.Table -eq $Gate.InvoiceTable -and $Gate.InvIdColumn -and $Gate.DiscountColumn) {
            $repairedRows = Repair-InvoiceDiscount -Source $src -Destination $dst -IdColumn $Gate.InvIdColumn `
                -DiscountColumn $Gate.DiscountColumn -Fix $Gate.DiscountFix
        } else {
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
        $copied++
    }

    $note = 'المجلد ده هو اللي البرنامج بيقرأ منه.'
    if ($Force) { $note += ' اتكتب بأمر -Force رغم إن البوابة فيها عيوب قاتلة.' }
    if ($repairedRows -gt 0) { $note += " واتصلّح خصم $repairedRows فاتورة في ملف الفواتير." }
    $readme = Join-Path $dir 'اقرأني-import.txt'
    $lines = @(
        $note,
        '',
        'الملفات اللي جوه:',
        ('  ' + (($Index | Where-Object { $wanted -contains $_.Table } | ForEach-Object { $_.Table }) -join ', ')),
        '',
        'قبل الاستيراد راجع تقرير البوابة في المجلد 00-بوابة-الاستيراد.',
        'حكم بوابة البرنامج هو الحكم النهائي لو اختلف مع الميديكال كيت.'
    )
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($readme, ($lines -join "`r`n"), $enc)

    return [pscustomobject]@{ Files = $copied + 1; RepairedRows = $repairedRows; Note = $note; Path = $dir }
}

# Rewrites one CSV, replacing the discount column for the invoices the gate repaired.
function Repair-InvoiceDiscount {
    param([string]$Source, [string]$Destination, [string]$IdColumn, [string]$DiscountColumn, [hashtable]$Fix)

    $rows = @(Read-CsvFile -Path $Source)
    if ($rows.Count -eq 0) { Copy-Item -LiteralPath $Source -Destination $Destination -Force; return 0 }
    $header = @($rows[0])
    $idIdx = [Array]::IndexOf($header, $IdColumn)
    $dIdx = [Array]::IndexOf($header, $DiscountColumn)
    if ($idIdx -lt 0 -or $dIdx -lt 0) { Copy-Item -LiteralPath $Source -Destination $Destination -Force; return 0 }

    $out = New-Object System.Collections.ArrayList
    [void]$out.Add($header)
    $changed = 0
    for ($i = 1; $i -lt $rows.Count; $i++) {
        $r = @($rows[$i])
        $key = [string]$r[$idIdx]
        if ($Fix.ContainsKey($key)) {
            while ($r.Count -le $dIdx) { $r += '' }
            $r[$dIdx] = ([double]$Fix[$key]).ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)
            $changed++
        }
        [void]$out.Add($r)
    }
    $enc = New-Object System.Text.UTF8Encoding($true)
    $sb = New-Object System.Text.StringBuilder
    foreach ($r in $out) { [void]$sb.AppendLine((ConvertTo-CsvLine -Values @($r))) }
    [System.IO.File]::WriteAllText($Destination, $sb.ToString(), $enc)
    return $changed
}
