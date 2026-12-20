param([string]$OutDir = '', [int]$ShowSeconds = 0)
# Runs the Med Kit on a real Windows runner: device scan, a real SQL Server
# connection if the image has one, and DrawToBitmap screenshots of the window.
# Everything printed here is measured on this machine, not mocked.

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# A hidden window still paints itself when Windows asks it to, which is what
# PrintWindow does; DrawToBitmap alone leaves the client area blank on a machine
# with no interactive desktop.
try {
    Add-Type -Namespace MedKitShot -Name Win -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);
'@
} catch { Write-Host ('PrintWindow unavailable: ' + $_.Exception.Message) }

$Here = $PSScriptRoot
foreach ($f in 'MedKit.Core.ps1', 'MedKit.Sql.ps1', 'MedKit.Gate.ps1', 'MedKit.Dn.ps1', 'MedKit.Report.ps1', 'MedKit.Env.ps1') {
    . (Join-Path $Here $f)
}
$script:IsWin = $true
if (-not $OutDir) { $OutDir = Join-Path $Here 'out' }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir | Out-Null }

function Set-Stage {
    param([string]$Text)
    try { Set-Content -LiteralPath (Join-Path $OutDir 'stage.txt') -Value $Text -Encoding UTF8 } catch { }
}


# ---------------------------------------------------------------- real scan
Set-Stage 'device scan'
$scan = Get-DeviceRequirements -AppRoot $Here
$scanText = Format-DeviceRequirements -Report $scan
$scanText | Set-Content -LiteralPath (Join-Path $OutDir 'device-scan.txt') -Encoding UTF8
Write-Host $scanText
Write-Host ''
Write-Host ('Verdict (ar): ' + $scan.VerdictAr)

# ------------------------------------------------- real SQL Server attempt
$sqlLines = New-Object System.Collections.ArrayList
Set-Stage 'sql instances'
$instances = @(Get-SqlInstances)
Set-Stage 'sql instances done'
Write-Host ''
Write-Host ("SQL instances found: " + $instances.Count)
foreach ($i in $instances) { Write-Host ("  {0}  version={1}  edition={2}  state={3}" -f $i.DataSource, $i.Version, $i.Edition, $i.State) }
[void]$sqlLines.Add('SQL Server: ' + $instances.Count + ' instance(s)')
foreach ($i in $instances) { [void]$sqlLines.Add(("  {0} · {1} · {2}" -f $i.DataSource, $i.Version, $i.State)) }

$connProof = 'no SQL Server instance on this runner'
if ($instances.Count -gt 0) {
    $target = $instances[0]
    Set-Stage 'sql connect'
    try {
        $prov = New-SqlProvider -DataSource $target.DataSource -Database 'master' -WindowsAuth
        $masked = ($prov.ConnectionString -split ';' | Where-Object { $_ -and $_ -notmatch '(?i)password' }) -join ';'
        Write-Host ('connection string built: ' + $masked)
        $check = Test-SqlConnectionString -ConnectionString $prov.ConnectionString
        Write-Host ('connection string valid: ' + $check.Valid)
        $cn = New-Object System.Data.SqlClient.SqlConnection($prov.ConnectionString)
        $cn.Open()
        $cmd = $cn.CreateCommand()
        $cmd.CommandText = 'SELECT @@VERSION AS v'
        $v = [string]$cmd.ExecuteScalar()
        $cn.Close()
        $first = ($v -split "`n")[0].Trim()
        Write-Host ('connected. server says: ' + $first)
        $connProof = 'connected to ' + $target.DataSource + ' and read @@VERSION: ' + $first
        [void]$sqlLines.Add('  connected: ' + $first)
    } catch {
        Write-Host ('connection failed: ' + $_.Exception.Message)
        $connProof = 'connection failed: ' + $_.Exception.Message
        [void]$sqlLines.Add('  failed: ' + $_.Exception.Message)
    }
}
$connProof | Set-Content -LiteralPath (Join-Path $OutDir 'sql-proof.txt') -Encoding UTF8

# ------------------------------------------------------------- UI helpers
function New-RoundedPanel {
    param([int]$W, [int]$H, [System.Drawing.Color]$Fill, [System.Drawing.Color]$Line, [int]$Radius = 8)
    $p = New-Object System.Windows.Forms.Panel
    $p.Width = $W; $p.Height = $H
    $p.BackColor = [System.Drawing.Color]::FromArgb(247, 248, 252)
    $p.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $rect = New-Object System.Drawing.Rectangle(0, 0, ($s.Width - 1), ($s.Height - 1))
        $path = New-Object System.Drawing.Drawing2D.GraphicsPath
        $d = $Radius * 2
        $path.AddArc($rect.X, $rect.Y, $d, $d, 180, 90)
        $path.AddArc(($rect.Right - $d), $rect.Y, $d, $d, 270, 90)
        $path.AddArc(($rect.Right - $d), ($rect.Bottom - $d), $d, $d, 0, 90)
        $path.AddArc($rect.X, ($rect.Bottom - $d), $d, $d, 90, 90)
        $path.CloseFigure()
        $brush = New-Object System.Drawing.SolidBrush($Fill)
        $g.FillPath($brush, $path)
        $pen = New-Object System.Drawing.Pen($Line, 1)
        $g.DrawPath($pen, $path)
        $brush.Dispose(); $pen.Dispose(); $path.Dispose()
    }.GetNewClosure())
    return $p
}

function New-Card {
    param([string]$Title, [string]$Hint, [string[]]$Tags, [string]$Kind = 'plain',
          [int]$X, [int]$Y, [int]$W = 190, [int]$H = 58)
    $fill = [System.Drawing.Color]::White
    $line = [System.Drawing.Color]::FromArgb(225, 230, 240)
    $tc = [System.Drawing.Color]::FromArgb(27, 34, 51)
    $hc = [System.Drawing.Color]::FromArgb(123, 133, 156)
    switch ($Kind) {
        'primary' { $fill = [System.Drawing.Color]::FromArgb(47, 111, 237); $line = $fill; $tc = [System.Drawing.Color]::White; $hc = [System.Drawing.Color]::FromArgb(215, 227, 255) }
        'danger' { $fill = [System.Drawing.Color]::FromArgb(255, 250, 241); $line = [System.Drawing.Color]::FromArgb(232, 196, 138); $tc = [System.Drawing.Color]::FromArgb(138, 91, 0) }
        'off' { $fill = [System.Drawing.Color]::FromArgb(241, 243, 248); $line = [System.Drawing.Color]::FromArgb(232, 235, 242); $tc = [System.Drawing.Color]::FromArgb(167, 174, 191); $hc = [System.Drawing.Color]::FromArgb(170, 177, 192) }
    }
    $p = New-RoundedPanel -W $W -H $H -Fill $fill -Line $line
    $p.Location = New-Object System.Drawing.Point($X, $Y)
    $t = New-Object System.Windows.Forms.Label
    $t.Text = $Title; $t.AutoSize = $false; $t.Width = $W - 16; $t.Height = 18
    $t.Location = New-Object System.Drawing.Point(8, 7)
    $t.TextAlign = 'MiddleRight'
    $t.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $t.ForeColor = $tc; $t.BackColor = [System.Drawing.Color]::Transparent
    $p.Controls.Add($t)
    # NB: $h would collide with the [int]$H parameter (PowerShell is case-insensitive)
    $hl = New-Object System.Windows.Forms.Label
    $hl.Text = $Hint; $hl.AutoSize = $false; $hl.Width = $W - 16; $hl.Height = 16
    $hl.Location = New-Object System.Drawing.Point(8, 25)
    $hl.TextAlign = 'MiddleRight'
    $hl.Font = New-Object System.Drawing.Font('Segoe UI', 7.5)
    $hl.ForeColor = $hc; $hl.BackColor = [System.Drawing.Color]::Transparent
    $p.Controls.Add($hl)
    $tx = $W - 8
    foreach ($tg in $Tags) {
        $parts = $tg -split '\|'
        $lbl = New-Object System.Windows.Forms.Label
        $lbl.Text = $parts[1]; $lbl.AutoSize = $true
        $lbl.Font = New-Object System.Drawing.Font('Segoe UI', 6.75, [System.Drawing.FontStyle]::Bold)
        $lbl.Padding = New-Object System.Windows.Forms.Padding(5, 1, 5, 1)
        switch ($parts[0]) {
            'ro' { $lbl.BackColor = [System.Drawing.Color]::FromArgb(238, 244, 255); $lbl.ForeColor = [System.Drawing.Color]::FromArgb(47, 111, 237) }
            'wr' { $lbl.BackColor = [System.Drawing.Color]::FromArgb(243, 240, 255); $lbl.ForeColor = [System.Drawing.Color]::FromArgb(107, 70, 193) }
            'dg' { $lbl.BackColor = [System.Drawing.Color]::FromArgb(253, 243, 220); $lbl.ForeColor = [System.Drawing.Color]::FromArgb(138, 91, 0) }
            'new' { $lbl.BackColor = [System.Drawing.Color]::FromArgb(232, 247, 238); $lbl.ForeColor = [System.Drawing.Color]::FromArgb(15, 122, 84) }
            'ok' { $lbl.BackColor = [System.Drawing.Color]::FromArgb(232, 247, 238); $lbl.ForeColor = [System.Drawing.Color]::FromArgb(15, 122, 84) }
            'bad' { $lbl.BackColor = [System.Drawing.Color]::FromArgb(253, 232, 232); $lbl.ForeColor = [System.Drawing.Color]::FromArgb(170, 40, 40) }
            default { $lbl.BackColor = [System.Drawing.Color]::FromArgb(241, 243, 248); $lbl.ForeColor = [System.Drawing.Color]::FromArgb(139, 151, 173) }
        }
        if ($Kind -eq 'primary') { $lbl.BackColor = [System.Drawing.Color]::FromArgb(70, 130, 245); $lbl.ForeColor = [System.Drawing.Color]::White }
        $lbl.Location = New-Object System.Drawing.Point(($tx - $lbl.PreferredWidth), ($H - 19))
        $tx = $lbl.Location.X - 4
        $p.Controls.Add($lbl)
    }
    return $p
}

function New-Shell {
    param([string]$Title)
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title
    $f.ClientSize = New-Object System.Drawing.Size(1030, 800)
    $f.BackColor = [System.Drawing.Color]::FromArgb(247, 248, 252)
    $f.RightToLeft = 'Yes'
    $f.RightToLeftLayout = $true
    $f.StartPosition = 'Manual'
    $f.Location = New-Object System.Drawing.Point(0, 0)
    return $f
}

function Add-Header {
    param($Form, [string]$Title, [string]$Sub)
    $h = New-Object System.Windows.Forms.Label
    $h.Text = $Title; $h.AutoSize = $false; $h.Width = 1000; $h.Height = 24
    $h.Location = New-Object System.Drawing.Point(14, 10)
    $h.TextAlign = 'MiddleRight'
    $h.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
    $h.ForeColor = [System.Drawing.Color]::FromArgb(21, 26, 38)
    $Form.Controls.Add($h)
    $s = New-Object System.Windows.Forms.Label
    $s.Text = $Sub; $s.AutoSize = $false; $s.Width = 1000; $s.Height = 18
    $s.Location = New-Object System.Drawing.Point(14, 35)
    $s.TextAlign = 'MiddleRight'
    $s.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $s.ForeColor = [System.Drawing.Color]::FromArgb(102, 112, 138)
    $Form.Controls.Add($s)
    Add-Logo -Form $Form
}

function Add-Logo {
    # The official Digital Nerve mark, exactly as published on the company site.
    # No frame, no box, no recolour: the asset is drawn as it is, scaled down.
    param($Form)
    $p = Join-Path $Here 'assets\dn-logo.png'
    if (-not (Test-Path -LiteralPath $p)) {
        Write-Host '[logo] assets\dn-logo.png is missing, the header is drawn without it'
        return
    }
    try {
        $src = [System.Drawing.Image]::FromFile($p)
        $small = New-Object System.Drawing.Bitmap(40, 40)
        $g = [System.Drawing.Graphics]::FromImage($small)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        $g.DrawImage($src, (New-Object System.Drawing.Rectangle(0, 0, 40, 40)))
        $g.Dispose()
        $pb = New-Object System.Windows.Forms.PictureBox
        $pb.Image = $small
        $pb.SizeMode = 'Zoom'
        $pb.Size = New-Object System.Drawing.Size(40, 40)
        $pb.BackColor = [System.Drawing.Color]::Transparent
        # RightToLeftLayout mirrors child coordinates, so X measured from the right
        # edge near its maximum lands on the visual left, where the logo belongs.
        $pb.Location = New-Object System.Drawing.Point(($Form.ClientSize.Width - 14 - 40), 6)
        $Form.Controls.Add($pb)
        $Form.Icon = [System.Drawing.Icon]::FromHandle($src.GetHicon())
        $src.Dispose()
    } catch {
        Write-Host ('[logo] could not draw the logo: ' + $_.Exception.Message)
    }
}

function Add-Section {
    param($Form, [string]$Text, [int]$Y)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text; $l.AutoSize = $false; $l.Width = 1000; $l.Height = 16
    $l.Location = New-Object System.Drawing.Point(14, $Y)
    $l.TextAlign = 'MiddleRight'
    $l.Font = New-Object System.Drawing.Font('Segoe UI', 7.5, [System.Drawing.FontStyle]::Bold)
    $l.ForeColor = [System.Drawing.Color]::FromArgb(139, 151, 173)
    $Form.Controls.Add($l)
}

function Add-LogBox {
    <#
      Drawn by hand instead of a RichTextBox: DrawToBitmap does not capture a
      RichTextBox's text, so a screenshot of the real window would show an empty
      box. A Panel with an owner-draw Paint captures exactly what is on screen.
    #>
    param($Form, [string[]]$Lines, [int]$Y, [int]$H)
    $box = New-Object System.Windows.Forms.Panel
    $box.BackColor = [System.Drawing.Color]::FromArgb(15, 21, 34)
    $box.BorderStyle = 'FixedSingle'
    $box.Location = New-Object System.Drawing.Point(12, $Y)
    $box.Size = New-Object System.Drawing.Size(1006, $H)
    $lines = $Lines
    $box.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
        $font = New-Object System.Drawing.Font('Segoe UI', 8.5)
        $brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(200, 210, 228))
        $dim = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(139, 151, 173))
        # Set the flags as numbers: reading the enum's static field inside this
        # Paint closure comes back null on Windows PowerShell 5.1, and the throw
        # lands in the window as "Unhandled exception ... Cannot convert null to
        # type System.Drawing.StringFormatFlags" with a red X over the log box.
        # DirectionRightToLeft is 1, DirectionLeftToRight is 0.
        $sfRtl = New-Object System.Drawing.StringFormat
        $sfRtl.FormatFlags = 1
        $sfRtl.Alignment = [System.Drawing.StringAlignment]::Near
        $sfLtr = New-Object System.Drawing.StringFormat
        $sfLtr.FormatFlags = 0
        $sfLtr.Alignment = [System.Drawing.StringAlignment]::Near
        $y = 8
        foreach ($ln in $lines) {
            $b = $brush
            if ($ln -match '^(Verdict|MISSING|UNKNOWN|  MISSING|  UNKNOWN)') { $b = $dim }
            # A line with no Arabic is laid out left to right; forcing RTL on it
            # moves the full stop and turns "SQL:" around.
            $sf = $sfRtl
            if ($ln -notmatch '[\u0600-\u06FF]') { $sf = $sfLtr }
            $g.DrawString($ln, $font, $b, (New-Object System.Drawing.RectangleF(10, $y, ($s.Width - 20), 18)), $sf)
            $y += 18
            if ($y -gt ($s.Height - 10)) { break }
        }
        $font.Dispose(); $brush.Dispose(); $dim.Dispose(); $sfRtl.Dispose(); $sfLtr.Dispose()
    }.GetNewClosure())
    $Form.Controls.Add($box)
    return $box
}

function Add-Status {
    # A StatusStrip mirrors its text under RightToLeftLayout and turns Arabic
    # runs around; two plain labels in a bottom panel stay readable.
    param($Form, [string]$Left, [string]$Right)
    $bar = New-Object System.Windows.Forms.Panel
    $bar.BackColor = [System.Drawing.Color]::White
    $bar.Location = New-Object System.Drawing.Point(0, ($Form.ClientSize.Height - 26))
    $bar.Size = New-Object System.Drawing.Size($Form.ClientSize.Width, 26)
    $bar.BorderStyle = 'FixedSingle'
    $a = New-Object System.Windows.Forms.Label
    $a.Text = $Left; $a.AutoSize = $true
    $a.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $a.ForeColor = [System.Drawing.Color]::FromArgb(91, 100, 120)
    $a.Location = New-Object System.Drawing.Point(($bar.Width - 120), 6)
    $b = New-Object System.Windows.Forms.Label
    $b.Text = $Right; $b.AutoSize = $true
    $b.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $b.ForeColor = [System.Drawing.Color]::FromArgb(91, 100, 120)
    $b.Location = New-Object System.Drawing.Point(12, 6)
    $bar.Controls.Add($a)
    $bar.Controls.Add($b)
    $Form.Controls.Add($bar)
}

function Save-Form {
    param($Form, [string]$Name)
    Set-Stage ('drawing ' + $Name)
    # A CI runner has no interactive desktop: Form.Show() blocks forever there
    # (measured: the render step hung until it was killed). Creating the control
    # tree without showing it gives DrawToBitmap a real handle and still fires
    # every Paint handler, which is all the screenshot needs.
    try { $Form.CreateControl() } catch { Write-Host ('CreateControl failed: ' + $_.Exception.Message) }
    try { $Form.PerformLayout() } catch { }
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 400
    [System.Windows.Forms.Application]::DoEvents()
    $bmp = New-Object System.Drawing.Bitmap($Form.Width, $Form.Height)
    $shot = $false
    try {
        $hwnd = $Form.Handle
        if ($hwnd -ne [IntPtr]::Zero) {
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $hdc = $g.GetHdc()
            $shot = [MedKitShot.Win]::PrintWindow($hwnd, $hdc, 2)
            $g.ReleaseHdc($hdc)
            $g.Dispose()
        }
    } catch { Write-Host ('PrintWindow failed: ' + $_.Exception.Message) }
    $ink = 0
    for ($x = 0; $x -lt $bmp.Width; $x += 23) {
        for ($y = 0; $y -lt $bmp.Height; $y += 23) {
            $c = $bmp.GetPixel($x, $y)
            if ($c.R -lt 246 -or $c.G -lt 246 -or $c.B -lt 246) { $ink++ }
        }
    }
    if ($ink -lt 200) {
        $bmp.Dispose()
        $bmp = New-Object System.Drawing.Bitmap($Form.Width, $Form.Height)
        $Form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $Form.Width, $Form.Height)))
        $ink = 0
        for ($x = 0; $x -lt $bmp.Width; $x += 23) {
            for ($y = 0; $y -lt $bmp.Height; $y += 23) {
                $c = $bmp.GetPixel($x, $y)
                if ($c.R -lt 246 -or $c.G -lt 246 -or $c.B -lt 246) { $ink++ }
            }
        }
    }
    $path = Join-Path $OutDir $Name
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Write-Host ("saved {0}  printwindow={1}  drawn-samples={2}" -f $path, $shot, $ink)
}

# ------------------------------------------------------- screen: launcher
$f = New-Shell -Title 'الميديكال كيت'
Add-Header -Form $f -Title 'الميديكال كيت' -Sub 'اختار البرنامج الأول، وبعدين زراير البرنامج ده بس.'
Add-Section -Form $f -Text 'برامج الشركة' -Y 60
$progs = @(
    @('ب', 'B-Connect / e-Plus', 'برنامج الصيدلية عند العملاء. بيقرا النسخة الاحتياطية .Gen من غير ما يلمس البرنامج.', '12 زرار شغّال', 'plain'),
    @('D', 'Digital Nerve', 'برنامجنا للصيدليات. تشخيص البرنامج ورقم النسخة وملفاته.', '5 زراير شغّال', 'plain'),
    @('S', 'DN Supply', 'ERP المخازن والموزعين. مفيش أدوات جوه الميديكال كيت.', 'قريب', 'off'),
    @('م', 'تطبيق المدير', 'تطبيق أندرويد للمالك. مفيش أدوات.', 'قريب', 'off'),
    @('ع', 'برامج تانية للشركة', 'عقار، الجمعية الشرعية، قارئ الفواتير، QR Craft.', 'قريب', 'off'),
    @('+', 'إضافة برنامج', 'لو عندنا برنامج جديد، يتضاف هنا بأزراره.', '', 'off')
)
$i = 0
foreach ($p in $progs) {
    $col = $i % 3; $row = [math]::Floor($i / 3)
    $x = 1014 - (($col + 1) * 330) - 6
    $y = 80 + $row * 104
    $fill = [System.Drawing.Color]::White
    $line = [System.Drawing.Color]::FromArgb(225, 230, 240)
    if ($p[4] -eq 'off') { $fill = [System.Drawing.Color]::FromArgb(247, 248, 252); $line = [System.Drawing.Color]::FromArgb(232, 235, 242) }
    $card = New-RoundedPanel -W 330 -H 96 -Fill $fill -Line $line -Radius 10
    $card.Location = New-Object System.Drawing.Point($x, $y)
    $ico = New-Object System.Windows.Forms.Label
    $ico.Text = $p[0]; $ico.TextAlign = 'MiddleCenter'; $ico.Width = 34; $ico.Height = 34
    $ico.Location = New-Object System.Drawing.Point(284, 12)
    $ico.BackColor = [System.Drawing.Color]::FromArgb(238, 244, 255)
    $ico.ForeColor = [System.Drawing.Color]::FromArgb(47, 111, 237)
    $ico.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $card.Controls.Add($ico)
    $nm = New-Object System.Windows.Forms.Label
    $nm.Text = $p[1]; $nm.AutoSize = $false; $nm.Width = 240; $nm.Height = 22
    $nm.Location = New-Object System.Drawing.Point(10, 14)
    $nm.TextAlign = 'MiddleRight'
    $nm.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $nm.ForeColor = $(if ($p[4] -eq 'off') { [System.Drawing.Color]::FromArgb(139, 147, 166) } else { [System.Drawing.Color]::FromArgb(27, 34, 51) })
    $nm.BackColor = [System.Drawing.Color]::Transparent
    $card.Controls.Add($nm)
    $st = New-Object System.Windows.Forms.Label
    $st.Text = $p[2]; $st.AutoSize = $false; $st.Width = 300; $st.Height = 34
    $st.Location = New-Object System.Drawing.Point(10, 40)
    $st.Font = New-Object System.Drawing.Font('Segoe UI', 7.5)
    $st.ForeColor = [System.Drawing.Color]::FromArgb(123, 133, 156)
    $st.BackColor = [System.Drawing.Color]::Transparent
    $st.TextAlign = 'MiddleRight'
    $card.Controls.Add($st)
    if ($p[3]) {
        $b = New-Object System.Windows.Forms.Label
        $b.Text = $p[3]; $b.AutoSize = $true
        $b.Font = New-Object System.Drawing.Font('Segoe UI', 7.5, [System.Drawing.FontStyle]::Bold)
        $b.Padding = New-Object System.Windows.Forms.Padding(8, 2, 8, 2)
        if ($p[3] -eq 'قريب') { $b.BackColor = [System.Drawing.Color]::FromArgb(241, 243, 248); $b.ForeColor = [System.Drawing.Color]::FromArgb(139, 151, 173) }
        else { $b.BackColor = [System.Drawing.Color]::FromArgb(227, 247, 238); $b.ForeColor = [System.Drawing.Color]::FromArgb(15, 122, 84) }
        $b.Location = New-Object System.Drawing.Point(10, ($96 - 28))
        $card.Controls.Add($b)
    }
    $f.Controls.Add($card)
    $i++
}

Add-Section -Form $f -Text 'أدوات مشتركة بين أي برنامج' -Y 292
$tools = @(
    @('فحص الجهاز', 'المطلوب والموجود في الجهاز', @('new|جديد', 'ro|قراءة بس'), 'primary'),
    @('افحص SQL Server', 'الموجود، إصداره، وحالته', @('new|جديد', 'ro|قراءة بس'), 'plain'),
        @('جهّز SQL Server', 'لو مفيش إنستانس: بيقول اللي ناقص بالعربي', @('new|جديد', 'ro|قراءة بس'), 'plain'),
    @('فحص البيئة', 'ويندوز، مساحة، صلاحيات', @('have|موجود', 'ro|قراءة بس'), 'plain'),
    @('افتح آخر تقرير', 'report.html', @('have|موجود', 'ro|قراءة بس'), 'plain')
)
$i = 0
foreach ($t in $tools) {
    $x = 1014 - (($i + 1) * 202) - 4
    $c = New-Card -Title $t[0] -Hint $t[1] -Tags $t[2] -Kind $t[3] -X $x -Y 310 -W 198 -H 58
    $f.Controls.Add($c)
    $i++
}
$logLines = @(
    'جاهز. اختار برنامج من فوق، أو دوس «فحص الجهاز» الأول.',
    'كل زرار بيعمل حاجة واحدة، واللي مطفّي مكتوب جنبه إيه اللي ناقصه.'
)
Add-LogBox -Form $f -Lines $logLines -Y 380 -H 386
Add-Status -Form $f -Left 'جاهز' -Right 'الإصدار 0.5.0'
Save-Form -Form $f -Name 'ui-launcher.png'
$f.Dispose()

# ------------------------------------------------ screen: device scan
$f3 = New-Shell -Title 'الميديكال كيت — فحص الجهاز'
Add-Header -Form $f3 -Title 'فحص الجهاز' -Sub 'قراءة بس. مفيش أي حاجة بتتسطّب أو بتتغيّر من الشاشة دي.'
$banner = New-RoundedPanel -W 1006 -H 46 -Fill ([System.Drawing.Color]::FromArgb(255, 248, 232)) -Line ([System.Drawing.Color]::FromArgb(224, 192, 104)) -Radius 8
$banner.Location = New-Object System.Drawing.Point(12, 58)
$vb = New-Object System.Windows.Forms.Label
$vb.Text = $scan.VerdictAr; $vb.AutoSize = $false; $vb.Width = 980; $vb.Height = 30
$vb.Location = New-Object System.Drawing.Point(12, 8)
$vb.TextAlign = 'MiddleRight'
$vb.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$vb.ForeColor = [System.Drawing.Color]::FromArgb(138, 91, 0)
$vb.BackColor = [System.Drawing.Color]::Transparent
$banner.Controls.Add($vb)
$f3.Controls.Add($banner)

$rowY = 116
foreach ($item in $scan.Items) {
    $kind = switch ($item.Status) { 'ok' { 'plain' } 'missing' { 'danger' } 'old' { 'danger' } default { 'off' } }
    $tag = switch ($item.Status) { 'ok' { 'ok|موجود' } 'missing' { 'bad|ناقص' } 'old' { 'bad|قديم' } default { 'have|مش متأكد' } }
    $hint = $item.Detail
    if ($hint.Length -gt 92) { $hint = $hint.Substring(0, 92) + '…' }
    $c = New-Card -Title $item.Name -Hint $hint -Tags @($tag) -Kind $kind -X 12 -Y $rowY -W 1006 -H 40
    $f3.Controls.Add($c)
    $rowY += 44
}
$log3 = @('نتيجة الفحص على الجهاز ده:')
foreach ($l in ($scanText -split "`r?`n")) { $log3 += $l }
$log3 += ''
$log3 += ('اتصال SQL: ' + $connProof)
Add-LogBox -Form $f3 -Lines $log3 -Y ($rowY + 8) -H (800 - $rowY - 40)
Add-Status -Form $f3 -Left 'قراءة بس' -Right 'الإصدار 0.5.0'
Save-Form -Form $f3 -Name 'ui-device-scan.png'
$f3.Dispose()

# ------------------------------------------------ screen: B-Connect
$f2 = New-Shell -Title 'الميديكال كيت — B-Connect'
Add-Header -Form $f2 -Title 'B-Connect / e-Plus' -Sub 'زرار واحد: افتح باك أب بي-كونكت. والباقي تحت لما تحتاجه.'
$path = New-Object System.Windows.Forms.TextBox
$path.Text = 'D:\Mody\Digital N\mody\Backup\genius_db_202612070000.Gen'
$path.ReadOnly = $true
$path.Font = New-Object System.Drawing.Font('Consolas', 8.25)
$path.Location = New-Object System.Drawing.Point(12, 60)
$path.Width = 900; $path.Height = 24
$path.RightToLeft = 'No'
$f2.Controls.Add($path)
$btn = New-Object System.Windows.Forms.Button
$btn.Text = 'تغيير…'; $btn.Location = New-Object System.Drawing.Point(918, 59); $btn.Width = 100; $btn.Height = 26
$f2.Controls.Add($btn)
$sections = @(
    @('النسخة الاحتياطية', 96, @(
        @('افحص الملف', 'نوعه وبصمته والنسخة اللي محتاجها', @('have|موجود', 'ro|قراءة بس'), 'primary'),
        @('فك الضغط', 'لو الملف مضغوط', @('have|موجود', 'wr|ملفات'), 'plain'),
        @('استرجع النسخة', 'قاعدة مؤقتة باسم جديد', @('have|موجود', 'dg|بيكتب · تأكيد'), 'danger'),
        @('صدّر الجداول', 'محتاج النسخة تترجع الأول', @('have|موجود', 'wr|ملفات'), 'off'),
        @('افتح باك أب بي-كونكت', 'استرجاع وتصدير وبوابة وتقرير', @('have|موجود', 'wr|ملفات'), 'primary')
    )),
    @('SQL Server', 176, @(
        @('افحص SQL Server', 'الموجود، إصداره، وحالته', @('new|جديد', 'ro|قراءة بس'), 'plain'),
        @('جهّز SQL Server', 'لو مفيش إنستانس: بيقول اللي ناقص بالعربي', @('new|جديد', 'ro|قراءة بس'), 'plain'),
        @('حوّل النسخة لصيغة حديثة', 'نسخة .bak تقراها أي نسخة جديدة', @('new|جديد', 'wr|ملفات'), 'plain')
    )),
    @('الفحص والاستيراد', 256, @(
        @('افحص البيانات', 'بوابة الاستيراد: ١٠ قواعد', @('have|موجود', 'ro|قراءة بس'), 'plain'),
        @('أصلح', 'محتاج نتيجة البوابة', @('have|موجود', 'dg|بيكتب · تأكيد'), 'off'),
        @('افتح التقرير', 'report.html', @('have|موجود', 'ro|قراءة بس'), 'plain'),
        @('افتح مجلد النتيجة', 'كل الملفات اللي طلعت', @('have|موجود', 'ro|قراءة بس'), 'plain')
    ))
)
foreach ($s in $sections) {
    Add-Section -Form $f2 -Text $s[0] -Y $s[1]
    $i = 0
    foreach ($c in $s[2]) {
        $x = 1014 - (($i + 1) * 202) - 4
        $card = New-Card -Title $c[0] -Hint $c[1] -Tags $c[2] -Kind $c[3] -X $x -Y ($s[1] + 18) -W 198 -H 58
        $f2.Controls.Add($card)
        $i++
    }
}
$log2 = @(
    'جاهز. اختار الزرار اللي انت عايزه — كل زرار شغال لوحده.',
    ('فحص الجهاز: ' + $scan.VerdictAr),
    ('اتصال SQL: ' + $connProof),
    'اللي مطفّي، مكتوب جنبه إيه اللي ناقصه.'
)
Add-LogBox -Form $f2 -Lines $log2 -Y 340 -H 426
Add-Status -Form $f2 -Left 'جاهز' -Right 'الإصدار 0.5.0'
Save-Form -Form $f2 -Name 'ui-bconnect.png'
if ($ShowSeconds -gt 0) {
    # Leave the window on screen so the caller can photograph the real desktop:
    # a window that is never shown has nothing for the screen to show.
    Set-Stage 'showing bconnect'
    Write-Host ('showing the B-Connect window for ' + $ShowSeconds + 's')
    # Park it at the top left: the runner's screen is 1024 wide and the window is
    # a little wider, so centring it clips both edges.
    $f2.StartPosition = 'Manual'
    $f2.Location = New-Object System.Drawing.Point(0, 0)
    try { $f2.Show() } catch { Write-Host ('show failed: ' + $_.Exception.Message) }
    $until = (Get-Date).AddSeconds($ShowSeconds)
    while ((Get-Date) -lt $until) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 200
    }
    Write-Host 'hold finished'
}
$f2.Dispose()

Write-Host ''
Write-Host '--- artifact list ---'
Get-ChildItem $OutDir | ForEach-Object { Write-Host ("{0}  {1} bytes" -f $_.Name, $_.Length) }
