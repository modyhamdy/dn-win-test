# Digital Nerve Med Kit - the two faults we hit by hand on 9 Dec 2026
#   1) password: the reset code was rejected because the owner account name was unknown
#      (hesham was an admin, the owner login was `owner`, found by hand in the audit log)
#   2) number: 0.1.28.3 was never offered as an update because only three parts are compared
# Both are automated here so nobody repeats them by hand.

function Find-DnDataDir {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { $Root = 'C:\ProgramData\DigitalNerve' }
    $candidates = New-Object System.Collections.ArrayList
    [void]$candidates.Add((Join-Path $Root 'data'))
    if ($env:LOCALAPPDATA) { [void]$candidates.Add((Join-Path $env:LOCALAPPDATA 'DigitalNerve\data')) }
    if ($env:APPDATA) {
        [void]$candidates.Add((Join-Path $env:APPDATA 'digital-nerve'))
        [void]$candidates.Add((Join-Path $env:APPDATA 'Digital Nerve'))
    }
    foreach ($c in $candidates) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

function Read-DnAuditUsers {
    param([string]$AuditPath, [int]$Tail = 20000)
    $users = New-Object System.Collections.ArrayList
    if (-not (Test-Path $AuditPath)) { return $users }
    $lines = Get-Content -LiteralPath $AuditPath -Tail $Tail -ErrorAction SilentlyContinue
    foreach ($line in $lines) {
        if ($line -match '"a"\s*:\s*"مستخدم"') {
            if ($line -match '"d"\s*:\s*"([^"]+)"') {
                $u = $Matches[1]
                if (-not ($users -contains $u)) { [void]$users.Add($u) }
            }
        }
        if ($line -match 'فاشلة' -and $line -match '"u"\s*:\s*"([^"]+)"') {
            $u = $Matches[1]
            if (-not ($users -contains $u)) { [void]$users.Add($u) }
        }
    }
    return $users
}

function Get-DnOwnerCandidates {
    param([string]$DataDir)
    $result = [pscustomobject]@{ Candidates = @(); Evidence = @(); LastLogin = $null }
    $cands = New-Object System.Collections.ArrayList
    $evid = New-Object System.Collections.ArrayList

    $authFile = Join-Path $DataDir 'uninstall-auth.json'
    if (Test-Path $authFile) {
        try {
            $j = Get-Content -LiteralPath $authFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.u) { [void]$cands.Add([string]$j.u); [void]$evid.Add("uninstall-auth.json lists the last login as '$($j.u)' (not necessarily the owner).") }
        } catch { }
    }
    foreach ($name in @('audit-protected.log', 'audit-protected.mirror.log')) {
        $p = Join-Path $DataDir $name
        if (-not (Test-Path $p)) { continue }
        $users = Read-DnAuditUsers -AuditPath $p
        foreach ($u in $users) {
            if (-not ($cands -contains $u)) { [void]$cands.Add($u) }
        }
        if ($users.Count -gt 0) { [void]$evid.Add("$name lists user records: " + ($users -join ', ')) }
    }
    # a login literally named owner/admin is the strongest signal
    $ordered = @($cands | Sort-Object -Property @{ Expression = { if ($_ -match '(?i)^(owner|admin|manager|مالك)') { 0 } else { 1 } } })
    return [pscustomobject]@{ Candidates = $ordered; Evidence = @($evid) }
}

function Get-DnDeviceId {
    param([string]$DataDir)
    $patterns = @('net.json', 'license.json', 'device.json', 'machine.json')
    foreach ($f in $patterns) {
        $p = Join-Path $DataDir $f
        if (-not (Test-Path $p)) { continue }
        try {
            $txt = Get-Content -LiteralPath $p -Raw -Encoding UTF8
            $m = [regex]::Match($txt, 'DN-[0-9A-Fa-f]{4,6}-[0-9A-Fa-f]{4,6}-[0-9A-Fa-f]{4,6}-[0-9A-Fa-f]{4,6}')
            if ($m.Success) { return $m.Value }
        } catch { }
    }
    return $null
}

function Invoke-DnDiagnostics {
    param(
        [string]$Root = 'C:\ProgramData\DigitalNerve',
        [string]$InstalledVersion = '',
        [string]$CandidateVersion = ''
    )
    $report = [pscustomobject]@{
        DataDir = $null; OwnerCandidates = @(); Evidence = @(); DeviceId = $null
        VersionAdvice = $null; Notes = (New-Object System.Collections.ArrayList)
    }
    $dir = Find-DnDataDir -Root $Root
    if (-not $dir) {
        [void]$report.Notes.Add("No Digital Nerve data folder found under $Root. Run this on the pharmacy machine, or pass -DnRoot.")
        return $report
    }
    $report.DataDir = $dir
    $owner = Get-DnOwnerCandidates -DataDir $dir
    $report.OwnerCandidates = $owner.Candidates
    $report.Evidence = $owner.Evidence
    $report.DeviceId = Get-DnDeviceId -DataDir $dir

    if ($InstalledVersion -and $CandidateVersion) {
        $report.VersionAdvice = Get-VersionAdvice -Installed $InstalledVersion -Candidate $CandidateVersion
    }
    if ($report.OwnerCandidates.Count -eq 0) {
        [void]$report.Notes.Add('No user names found in the audit log. The owner name must be read from the Users screen.')
    }
    if (-not $report.DeviceId) {
        [void]$report.Notes.Add('No device id found in the data folder; the reset screen shows it.')
    }
    return $report
}

function New-DnPasswordRequest {
    param([pscustomobject]$Diag, [string]$OutPath, [string]$VerificationCode = '')
    $obj = [pscustomobject]@{
        generatedAt = (Get-Date).ToString('s')
        deviceId = $Diag.DeviceId
        ownerCandidates = @($Diag.OwnerCandidates)
        verificationCode = $VerificationCode
        evidence = @($Diag.Evidence)
        instruction = 'Open Forgot password -> Support code on the pharmacy machine, type one of ownerCandidates, and paste verificationCode into the panel to issue a reset code.'
    }
    $json = $obj | ConvertTo-Json -Depth 5
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($OutPath, $json, $enc)
    return $OutPath
}
