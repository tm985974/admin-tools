#region -- ADUserActions.Offboard.TargetList.psm1 ------------------------------
# Concern : Loads/caches the full AD user candidate list for the Offboard
#           target grid and applies the single-select inactivity filter.
#           Read-OffboardTargetUsers - loads (or reloads with -Force) the
#             full user list via Get-DomainUsers, caches it in
#             $script:UAOffAllUsers, then renders through the current filter.
#           Update-OffboardTargetGrid - re-applies the current filter
#             selection to the cached list and repopulates
#             $script:UAOffTargetGrid. Called directly by the filter
#             dropdown's SelectedIndexChanged - no AD round-trip needed to
#             switch filters, only to refresh the underlying data.
# Load order: 43a - depends on Services.AD.Connection.Query (Get-DomainUsers),
#                             Services.AD.Reporting (Set-GridData). Reads/
#                             writes $script:UAOffTargetGrid and
#                             $script:UAOffFilterCombo, set by
#                             ADUserActions.Offboard.Tab (Build-OffboardPanel).
# Split from: kept separate from ADUserActions.Offboard.Tab.psm1 - grid
#             population/filtering is a distinct responsibility from tab
#             construction, matching the ADAudit.Naming.Query / Naming.Tab
#             split already used elsewhere in this project.
#endregion

#region -- Shared script-scope state -------------------------------------------
# Cached full candidate list (all AD users, enabled + disabled). Populated by
# Read-OffboardTargetUsers, re-filtered client-side by Update-OffboardTargetGrid
# on every filter change - avoids a fresh AD query per filter click.
$script:UAOffAllUsers = $null
# Pasted list (Paste list... button): accounts shown by the "Pasted list" filter,
# and the ones selected for offboarding (single matches only).
$script:UAOffPasted       = $null
$script:UAOffPastedSelect = $null
$script:UAOffPastedFresh  = $false
#endregion

#region -- Read-OffboardTargetUsers ---------------------------------------------
function Read-OffboardTargetUsers {
    <#
    .SYNOPSIS
        Loads the full AD user list (enabled + disabled) for the Offboard
        target grid. Uses the cached list unless -Force is passed (first
        load, manual refresh, or after a completed offboarding run so
        processed accounts drop out of the visible set).
    #>
    param([switch]$Force)

    if (-not $script:UAOffTargetGrid) { return }

    if ($script:UAOffAllUsers -and -not $Force) {
        Update-OffboardTargetGrid
        return
    }

    if (Get-Command Set-Status -ErrorAction SilentlyContinue) {
        Set-Status 'Loading AD user list for offboarding...'
    }

    $srv = if ($script:UAContext -and $script:UAContext.TargetDC) { $script:UAContext.TargetDC } else { '' }

    try {
        $script:UAOffAllUsers = @(Get-DomainUsers -Server $srv -IncludeDisabled)
        Update-OffboardTargetGrid
        if (Get-Command Set-Status -ErrorAction SilentlyContinue) {
            Set-Status "Offboarding target list: $($script:UAOffAllUsers.Count) user(s) loaded." 'ok'
        }
    } catch {
        $script:UAOffAllUsers = @()
        Update-OffboardTargetGrid
        if (Get-Command Set-Status -ErrorAction SilentlyContinue) {
            Set-Status "Failed to load AD users: $($_.Exception.Message)" 'err'
        }
    }
}
#endregion

#region -- Update-OffboardTargetGrid --------------------------------------------
function Update-OffboardTargetGrid {
    <#
    .SYNOPSIS
        Applies the current filter dropdown selection (All / Inactive 90+
        days / Inactive 180+ days / Never logged in) to the cached user list
        and repopulates $script:UAOffTargetGrid. Purely client-side - no AD
        query. Safe to call before any data has loaded (renders empty).
    #>
    if (-not $script:UAOffTargetGrid) { return }

    $all    = @($script:UAOffAllUsers)
    $filter = if ($script:UAOffFilterCombo -and $script:UAOffFilterCombo.SelectedItem) {
        [string]$script:UAOffFilterCombo.SelectedItem
    } else { 'All' }

    $cutoff90  = (Get-Date).AddDays(-90)
    $cutoff180 = (Get-Date).AddDays(-180)

    $filtered = switch ($filter) {
        'Inactive 90+ days'  { @($all | Where-Object { $_.LastLogonDate -and $_.LastLogonDate -le $cutoff90 }) }
        'Inactive 180+ days' { @($all | Where-Object { $_.LastLogonDate -and $_.LastLogonDate -le $cutoff180 }) }
        'Never logged in'    { @($all | Where-Object { -not $_.LastLogonDate }) }
        'Pasted list'        { $set = $script:UAOffPasted; @($all | Where-Object { $set -and $set.ContainsKey(([string]$_.SamAccountName).ToLower()) }) }
        default              { $all }
    }

    $data = @($filtered | ForEach-Object {
        [PSCustomObject]@{
            SamAccountName = [string]$_.SamAccountName
            DisplayName    = [string]$_.DisplayName
            Enabled        = if ($_.Enabled) { 'Yes' } else { 'No' }
            LastLogon      = if ($_.LastLogonDate) { $_.LastLogonDate.ToString('yyyy-MM-dd') } else { 'Never' }
        }
    })

    $cols = @('SamAccountName','DisplayName','Enabled','LastLogon')
    Set-GridData -Grid $script:UAOffTargetGrid -Data $data -Columns $cols

    # Pasted list: select the accounts that matched exactly one pasted line
    # Only right after the paste: a refresh after Run Offboarding must not select them again.
    if ($filter -eq 'Pasted list' -and $script:UAOffPastedSelect -and $script:UAOffPastedFresh) {
        $script:UAOffPastedFresh = $false
        $script:UAOffTargetGrid.ClearSelection()
        foreach ($row in $script:UAOffTargetGrid.Rows) {
            $sam = ([string]$row.Cells['SamAccountName'].Value).ToLower()
            if ($script:UAOffPastedSelect.ContainsKey($sam)) { $row.Selected = $true }
        }
    }

    if (Get-Command Set-Status -ErrorAction SilentlyContinue) {
        Set-Status "Offboarding target list: $($filtered.Count) of $($all.Count) user(s) shown." 'info'
    }
}
#endregion

#region -- Pasted names -> accounts ---------------------------------------------
function Resolve-OffboardPastedNames {
    <#
    .SYNOPSIS
        Matches a pasted list against the loaded user list (no AD query).
        One entry per line (also ; or tab; commas split too, except a single
        "Last, First"). Each entry may be a sAMAccountName, DOMAIN\sam, a UPN
        or e-mail address, a display name, "First Last" or "Last, First".
        Returns one object per entry: Input, Accounts (sAMAccountNames),
        Status = Found / Several matches / Not found.
    #>
    param([string]$Text, $Users)

    $bySam = @{}; $byMail = @{}; $byName = @{}
    $addName = {
        param($Key, $Sam)
        $k = ([string]$Key).Trim().ToLower() -replace '\s+', ' '
        if (-not $k) { return }
        if (-not $byName.ContainsKey($k)) { $byName[$k] = New-Object System.Collections.Generic.List[string] }
        if (-not $byName[$k].Contains($Sam)) { $byName[$k].Add($Sam) }
    }
    foreach ($u in @($Users)) {
        $sam = [string]$u.SamAccountName
        if (-not $sam) { continue }
        $bySam[$sam.ToLower()] = $sam
        foreach ($m in @([string]$u.UserPrincipalName, [string]$u.EmailAddress, [string]$u.mail)) { if ($m) { $byMail[$m.ToLower()] = $sam } }
        & $addName $u.DisplayName $sam
        & $addName $u.Name $sam
        if ($u.GivenName -and $u.Surname) {
            & $addName "$($u.GivenName) $($u.Surname)" $sam
            & $addName "$($u.Surname), $($u.GivenName)" $sam
            & $addName "$($u.Surname) $($u.GivenName)" $sam
        }
    }
    $find = {
        param([string]$t)
        $t = $t.Trim().Trim('"', "'").Trim()
        if (-not $t) { return @() }
        $l = $t.ToLower()
        if ($l.Contains('\')) { $l = $l.Split('\')[-1] }
        if ($bySam.ContainsKey($l)) { return @($bySam[$l]) }
        if ($l.Contains('@')) {
            if ($byMail.ContainsKey($l)) { return @($byMail[$l]) }
            $local = $l.Split('@')[0]
            if ($bySam.ContainsKey($local)) { return @($bySam[$local]) }
            return @()
        }
        $k = $l -replace '\s+', ' '
        if ($byName.ContainsKey($k)) { return @($byName[$k].ToArray()) }
        return @()
    }

    $out = New-Object System.Collections.Generic.List[object]
    foreach ($line in ([string]$Text -split '[\r\n;\t]+')) {
        $line = $line.Trim()
        if (-not $line) { continue }
        $entries = @($line)
        $commas = @($line.ToCharArray() | Where-Object { $_ -eq ',' }).Count
        if ($commas -gt 1) { $entries = @($line -split ',') }
        elseif ($commas -eq 1 -and -not @(& $find $line).Count) { $entries = @($line -split ',') }
        foreach ($e in $entries) {
            $e = $e.Trim()
            if (-not $e) { continue }
            $hits = @(& $find $e)
            $out.Add([pscustomobject]@{
                Input    = $e
                Accounts = $hits
                Status   = $(if ($hits.Count -eq 1) { 'Found' } elseif ($hits.Count -gt 1) { 'Several matches' } else { 'Not found' })
            })
        }
    }
    return $out.ToArray()
}

function Show-OffboardPasteDialog {
    <#
    .SYNOPSIS
        Paste list... on the Offboard page: paste names or accounts, Find,
        then "Use these accounts" shows them with the "Pasted list" filter,
        the single matches selected (several matches shown, not selected).
    #>
    if (-not $script:UAOffAllUsers) { Read-OffboardTargetUsers -Force }
    $users = @($script:UAOffAllUsers)

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = 'Offboarding - paste a list'
    $dlg.Size = New-Object System.Drawing.Size(980, 600)
    $dlg.StartPosition = 'CenterParent'; $dlg.MinimizeBox = $false; $dlg.ShowInTaskbar = $false

    $lHelp = New-Object System.Windows.Forms.Label
    $lHelp.Text = 'One per line: account (jdoe), DOMAIN\jdoe, jdoe@company.com, "John Doe" or "Doe, John". Lists separated by ; or commas work too.'
    $lHelp.Location = New-Object System.Drawing.Point(10, 8); $lHelp.Size = New-Object System.Drawing.Size(950, 20)
    $txt = New-Object System.Windows.Forms.TextBox
    $txt.Multiline = $true; $txt.ScrollBars = 'Vertical'; $txt.AcceptsReturn = $true
    $txt.Location = New-Object System.Drawing.Point(10, 32); $txt.Size = New-Object System.Drawing.Size(300, 470)
    $txt.Font = New-Object System.Drawing.Font('Consolas', 9.5)
    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Location = New-Object System.Drawing.Point(320, 32); $grid.Size = New-Object System.Drawing.Size(635, 470)
    $grid.ReadOnly = $true; $grid.AllowUserToAddRows = $false; $grid.RowHeadersVisible = $false
    $grid.SelectionMode = 'FullRowSelect'; $grid.AutoSizeColumnsMode = 'Fill'
    foreach ($c in @('Pasted', 'Account', 'Display name', 'Enabled', 'Status')) { [void]$grid.Columns.Add(($c -replace ' ', ''), $c) }
    $lSum = New-Object System.Windows.Forms.Label
    $lSum.Location = New-Object System.Drawing.Point(320, 512); $lSum.Size = New-Object System.Drawing.Size(400, 20)
    $btnFind = New-StdButton -Text 'Find accounts' -X 10 -Y 510 -W 140 -H 30 -Parent $dlg
    $btnUse  = New-StdButton -Text 'Use these accounts' -X 730 -Y 510 -W 150 -H 30 -Parent $dlg
    $btnUse.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold); $btnUse.Enabled = $false
    $btnClose = New-StdButton -Text 'Cancel' -X 885 -Y 510 -W 70 -H 30 -Parent $dlg
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton = $btnClose
    $dlg.Controls.AddRange(@($lHelp, $txt, $grid, $lSum))

    $state = @{ Results = @(); Users = $users }
    $bySam = @{}; foreach ($u in $users) { if ($u.SamAccountName) { $bySam[([string]$u.SamAccountName).ToLower()] = $u } }
    $state.BySam = $bySam

    $btnFind.Add_Click({
        $state.Results = @(Resolve-OffboardPastedNames -Text $txt.Text -Users $state.Users)
        $grid.Rows.Clear()
        foreach ($r in $state.Results) {
            if (-not @($r.Accounts).Count) {
                $ix = $grid.Rows.Add(@($r.Input, '', '', '', $r.Status))
                $grid.Rows[$ix].DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(255, 220, 220)
                continue
            }
            foreach ($sam in @($r.Accounts)) {
                $u = $state.BySam[$sam.ToLower()]
                $ix = $grid.Rows.Add(@($r.Input, $sam, [string]$u.DisplayName, $(if ($u.Enabled) { 'Yes' } else { 'No' }), $r.Status))
                if ($r.Status -ne 'Found') { $grid.Rows[$ix].DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(255, 243, 176) }
            }
        }
        $f = @($state.Results | Where-Object { $_.Status -eq 'Found' }).Count
        $m = @($state.Results | Where-Object { $_.Status -eq 'Several matches' }).Count
        $n = @($state.Results | Where-Object { $_.Status -eq 'Not found' }).Count
        $lSum.Text = "$f found, $m with several matches (yellow, not selected), $n not found (red)"
        $btnUse.Enabled = [bool]($f + $m)
    }.GetNewClosure())

    $btnUse.Add_Click({
        $show = @{}; $sel = @{}
        foreach ($r in $state.Results) {
            foreach ($sam in @($r.Accounts)) { $show[$sam.ToLower()] = $true }
            if ($r.Status -eq 'Found') { $sel[([string]$r.Accounts[0]).ToLower()] = $true }
        }
        # Kept in $state: $script: inside a .GetNewClosure() block is the closure's own scope
        $state.Show = $show; $state.Select = $sel
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
    }.GetNewClosure())

    try {
        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    } finally { $dlg.Dispose() }
    $script:UAOffPasted       = $state.Show
    $script:UAOffPastedSelect = $state.Select
    $script:UAOffPastedFresh  = $true

    $combo = $script:UAOffFilterCombo
    if ($combo) {
        if (-not $combo.Items.Contains('Pasted list')) { [void]$combo.Items.Add('Pasted list') }
        if ([string]$combo.SelectedItem -eq 'Pasted list') { Update-OffboardTargetGrid }
        else { $combo.SelectedItem = 'Pasted list' }   # SelectedIndexChanged re-renders
    }
    UA-Log "Offboarding: pasted list - $($script:UAOffPastedSelect.Count) account(s) selected, $($script:UAOffPasted.Count) shown." 'info'
}
#endregion

Export-ModuleMember -Function `
    Read-OffboardTargetUsers, `
    Update-OffboardTargetGrid, `
    Resolve-OffboardPastedNames, `
    Show-OffboardPasteDialog
