# SAM_CollectionCheck.psm1   (LITE TIER)
#
# Software tab > right-click > "Check product collections...": shows a product's three
# collections and creates the missing ones (admin), without deploying anything.
#   <name> Installed      used by the Required deployment   query: installed software like "<pattern>"
#   <name> Not Installed  used by the Available deployment  members of "everyone" minus <name> Installed
#   <name> Available      licensed software (Available)     empty, devices added by hand
# Also lists the product's per-version collections ("Firefox ESR != 140.13.0"): they can
# be deleted once nothing is deployed to them. Deploy to production then finds the three
# collections by name.

function New-SamCollectionCheckPlan {
    param($App, [string]$DisplayName = '')
    $S = $global:SAM
    $P = New-SamProductionPlan -App $App -DisplayName $DisplayName
    $P.Mode = 'Check'
    $family = @{}
    foreach ($a in @($S.Cache.AppsByBase[[string]$App.BaseName])) { if ($a) { $family[$a.Name] = $true } }
    $rows = New-Object System.Collections.ArrayList
    foreach ($k in @('Installed', 'Not Installed', 'Available')) {
        $found = Find-SamProductCollection -Names $P.Names -Kind $k
        $r = if ($found) { New-SamProductionRow 'Available' $found $k 'found by name' $false } else { New-SamProductionRow 'Available' "$($P.Prefix) $k" $k 'new collection' $true }
        $r.Purpose = switch ($k) { 'Installed' { 'Required (upgrade everyone who has it)' } 'Not Installed' { 'Available to all' } default { 'Available (licensed: devices you add)' } }
        $r.Use = (-not $found) -and $k -ne 'Available'
        [void]$rows.Add($r)
    }
    $P.Rows = @($rows.ToArray())
    $P | Add-Member -NotePropertyName Family -NotePropertyValue $family -Force
    # The product's per-version collections
    $old = New-Object System.Collections.ArrayList
    foreach ($c in @($S.Cache.Collections | Where-Object { $_.Type -eq 'Device' -and (Test-SamVersionedName $_.Name) })) {
        foreach ($n in $P.Names) {
            if ($c.Name -like "$n *" -or $c.Name -ieq $n) {
                [void]$old.Add([pscustomobject]@{ Name = $c.Name; Members = $c.Members; Deployments = (Get-SamCollectionDeployText $c.Name) })
                break
            }
        }
    }
    $P | Add-Member -NotePropertyName OldCollections -NotePropertyValue @($old.ToArray()) -Force
    Update-SamProductionStatus $P
    return $P
}

# "Firefox ESR 140.13.0 (Required), ..." - the applications deployed to a collection.
function Get-SamCollectionDeployText {
    param([string]$Name)
    $list = @($global:SAM.Cache.Assignments | Where-Object { $_.Collection -eq $Name } | ForEach-Object { "$($_.AppName) ($($_.Purpose))" })
    if (-not $list.Count) { return '(nothing)' }
    return ($list -join ', ')
}

function Get-SamCollectionCheckChecks {
    param($Plan)
    $P = $Plan
    $S = $global:SAM
    $out = New-Object System.Collections.ArrayList
    $add = { param($Level, $Text) [void]$out.Add([pscustomobject]@{ Level = $Level; Text = $Text }) }
    $missing = @($P.Rows | Where-Object { $_.Status -ne 'exists' })
    $creating = @(Get-SamProductionCreates $P)
    if (-not $missing.Count) { & $add 'Info' 'All three collections exist. Deploy to production will use them.' }
    elseif (-not $P.IsAdmin) { & $add 'Warning' 'Creating collections needs the admin password.' }
    elseif (-not $creating.Count) { & $add 'Info' 'Nothing ticked to create.' }
    if ($creating.Count) {
        if (-not ([string]$P.Prefix).Trim()) { & $add 'Error' 'Type the collection name prefix.' }
        $ev = $S.Cache.CollectionsByName[([string]$P.Everyone).Trim()]
        if (-not $ev -or $ev.Type -ne 'Device') { & $add 'Error' 'Pick the collection that means "everyone" (new collections are limited to it; Not Installed = its members minus Installed).' }
        if (@($creating | Where-Object { $_.Kind -eq 'Installed' }).Count -and -not ([string]$P.ProductPattern).Trim('% ')) { & $add 'Error' 'Type the installed software name for the Installed query.' }
        foreach ($n in $creating) { & $add 'Info' "Will create '$($n.Name)': $($n.What)" }
        foreach ($mf in @(Get-SamMissingFolders $P.Folder)) { & $add 'Info' "New folder: Device Collections\$($mf.Path)" }
        if (-not ([string]$P.Folder).Trim()) { & $add 'Info' 'No folder picked: new collections go in the root of Device Collections.' }
    }
    $busy = @($P.OldCollections | Where-Object { $_.Deployments -ne '(nothing)' })
    if (@($P.OldCollections).Count) { & $add 'Info' "$(@($P.OldCollections).Count) per-version collection(s) of this product ($($busy.Count) still with deployments) - delete them on the Collections tab once nothing is deployed to them." }
    return @($out.ToArray())
}

function Invoke-SamCheckCollections {
    param([string]$AppName)
    $S = $global:SAM
    $app = $S.Cache.AppsByName[$AppName]
    if (-not $app) { Write-SamLog "Not found in the cache: $AppName - Refresh first." -Level Warning; return }
    Write-SamLog "[$AppName] Check product collections"
    $plan = New-SamCollectionCheckPlan -App $app -DisplayName (Get-SamAppDetectionName -AppName $AppName)
    $ui = New-SamCollectionCheckDialog -Plan $plan
    try { $go = ($ui.Form.ShowDialog((Get-SamOwnerForm)) -eq [System.Windows.Forms.DialogResult]::OK) }
    finally { $ui.Form.Dispose() }
    if (-not $go) { return }
    $creates = @(Get-SamProductionCreates $plan)
    if (-not $creates.Count) { return }
    $code = Get-SamCmCode -Lines @(Get-SamCollectionCreateLines $plan) -Note "Product collections: $($plan.Prefix)"
    if (-not (Confirm-SamBatch 'Create collections' 'Create these collections?' @($creates | ForEach-Object { "$($_.Name): $($_.What)" }) -Code $code)) { Write-SamLog '  Cancelled.'; return }
    if (Invoke-SamCollectionCreates $plan) { Write-SamLog "Created $($creates.Count) collection(s) for $($plan.Prefix)." -Level Success }
    Invoke-SamAfterSccmChange
}

# Every device collection folder to pick from; a path typed that does not exist is created.
function New-SamFolderCombo {
    param([int]$X, [int]$Y, [string]$Text)
    $c = New-Object System.Windows.Forms.ComboBox
    $c.Location = New-Object System.Drawing.Point($X, $Y); $c.Width = 300
    $c.DropDownStyle = 'DropDown'; $c.AutoCompleteMode = 'SuggestAppend'; $c.AutoCompleteSource = 'ListItems'; $c.MaxDropDownItems = 25
    foreach ($f in @($global:SAM.Cache.DeviceFolderPaths)) { if ($f) { [void]$c.Items.Add([string]$f) } }
    $c.Text = $Text
    Set-AppToolTip -Control $c -Text 'Pick a Device Collections folder (sub folders as Parent\Child). A path that does not exist yet is created. Blank = the root.'
    return $c
}

function New-SamCollectionCheckDialog {
    param($Plan)
    $S = $global:SAM
    $st = @{ Plan = $Plan; Loading = $false }
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Product collections - $($Plan.AppName)"
    $dlg.Size = New-Object System.Drawing.Size(1080, 680)
    $dlg.MinimumSize = New-Object System.Drawing.Size(900, 560)
    $dlg.StartPosition = 'CenterParent'; $dlg.MinimizeBox = $false; $dlg.ShowInTaskbar = $false
    $st.Form = $dlg

    $head = New-Object System.Windows.Forms.Label
    $head.Dock = 'Top'; $head.Height = 30; $head.Padding = New-Object System.Windows.Forms.Padding(10, 7, 10, 0)
    $head.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $head.Text = "$($Plan.BaseName): the collections every version is deployed to (an update never changes them)"

    $opt = New-Object System.Windows.Forms.Panel
    $opt.Dock = 'Top'; $opt.Height = 66
    $lbl = { param($t, $x, $y) $l = New-Object System.Windows.Forms.Label; $l.Text = $t; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point($x, ($y + 3)); $opt.Controls.Add($l) }
    & $lbl 'Collection name prefix:' 12 6
    $txtPrefix = New-Object System.Windows.Forms.TextBox; $txtPrefix.Location = New-Object System.Drawing.Point(200, 6); $txtPrefix.Width = 230; $txtPrefix.Text = $Plan.Prefix
    & $lbl 'Installed software like:' 450 6
    $txtPat = New-Object System.Windows.Forms.TextBox; $txtPat.Location = New-Object System.Drawing.Point(610, 6); $txtPat.Width = 250; $txtPat.Text = $Plan.ProductPattern
    & $lbl 'Everyone = members of:' 12 36
    $cboEv = New-Object System.Windows.Forms.ComboBox
    $cboEv.Location = New-Object System.Drawing.Point(200, 36); $cboEv.Width = 330
    $cboEv.DropDownStyle = 'DropDown'; $cboEv.AutoCompleteMode = 'SuggestAppend'; $cboEv.AutoCompleteSource = 'ListItems'; $cboEv.MaxDropDownItems = 25
    foreach ($c in @($S.Cache.Collections | Where-Object { $_.Type -eq 'Device' } | Sort-Object Name)) { [void]$cboEv.Items.Add($c.Name) }
    $cboEv.Text = [string]$Plan.Everyone
    & $lbl 'Folder for new collections:' 550 36
    $txtFolder = New-SamFolderCombo -X 720 -Y 36 -Text $Plan.Folder
    $opt.Controls.AddRange(@($txtPrefix, $txtPat, $cboEv, $txtFolder))
    $st.Prefix = $txtPrefix; $st.Pattern = $txtPat; $st.Everyone = $cboEv; $st.Folder = $txtFolder

    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.SplitterDistance = 170
    $l1 = New-Object System.Windows.Forms.Label; $l1.Dock = 'Top'; $l1.Height = 22; $l1.Padding = New-Object System.Windows.Forms.Padding(6, 4, 0, 0)
    $l1.Text = 'The three collections (tick a missing one to create it):'
    $g = New-SamCheckGrid -Columns @(
        @{ Name = 'Use'; Header = 'Create'; Check = $true; Width = 55 },
        @{ Name = 'Collection'; Header = 'Collection'; Fill = 35 },
        @{ Name = 'Purpose'; Header = 'Used for'; Width = 230 },
        @{ Name = 'Status'; Header = 'Status'; Width = 160 },
        @{ Name = 'Deployed'; Header = 'Deployed to it now'; Fill = 45 })
    $split.Panel1.Controls.Add($g); $split.Panel1.Controls.Add($l1)
    $l2 = New-Object System.Windows.Forms.Label; $l2.Dock = 'Top'; $l2.Height = 22; $l2.Padding = New-Object System.Windows.Forms.Padding(6, 4, 0, 0)
    $l2.Text = 'Per-version collections of this product (replaced by the three above; delete them on the Collections tab once nothing is deployed to them):'
    $g2 = New-SamCheckGrid -Columns @(
        @{ Name = 'Name'; Header = 'Collection'; Fill = 40 },
        @{ Name = 'Members'; Header = 'Members'; Width = 80 },
        @{ Name = 'Deployments'; Header = 'Deployed to it now'; Fill = 50 })
    foreach ($o in @($Plan.OldCollections)) { [void]$g2.Rows.Add(@($o.Name, $o.Members, $o.Deployments)) }
    $split.Panel2.Controls.Add($g2); $split.Panel2.Controls.Add($l2)
    $st.Grid = $g; $st.OldGrid = $g2

    $checks = New-Object System.Windows.Forms.RichTextBox
    $checks.Dock = 'Bottom'; $checks.Height = 80; $checks.ReadOnly = $true; $checks.BorderStyle = 'FixedSingle'
    $st.ChecksBox = $checks
    $foot = New-Object System.Windows.Forms.FlowLayoutPanel; $foot.Dock = 'Bottom'; $foot.Height = 44
    $btnGo = New-SamButton 'Create collections' 150 $global:SamClrGood
    $btnClose = New-SamButton 'Close' 100; $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $foot.Controls.AddRange(@($btnGo, $btnClose)); $dlg.CancelButton = $btnClose
    $st.CreateButton = $btnGo
    $dlg.Controls.Add($split); $dlg.Controls.Add($opt); $dlg.Controls.Add($head); $dlg.Controls.Add($checks); $dlg.Controls.Add($foot)

    $st.Load = {
        $P = $st.Plan
        $st.Loading = $true
        try {
            $gr = $st.Grid; $gr.Rows.Clear()
            foreach ($r in @($P.Rows)) {
                $exists = ($r.Status -eq 'exists')
                $ix = $gr.Rows.Add(@([bool]($r.Use -and -not $exists), $r.Collection, $r.Purpose, $r.Status, $(if ($exists) { Get-SamCollectionDeployText $r.Collection } else { '' })))
                if ($exists -or -not $P.IsAdmin) { $gr.Rows[$ix].Cells[0].ReadOnly = $true }
                $gr.Rows[$ix].DefaultCellStyle.BackColor = $(if ($exists) { [System.Drawing.Color]::Empty } elseif ($r.Use -and $r.Status -eq 'will be created') { $global:SamClrInfo } else { $global:SamClrWarn })
            }
        }
        finally { $st.Loading = $false }
    }.GetNewClosure()
    $st.Refresh = {
        $P = $st.Plan
        $P.Prefix = $st.Prefix.Text.Trim(); $P.ProductPattern = $st.Pattern.Text.Trim()
        $P.Everyone = $st.Everyone.Text.Trim(); $P.Folder = $st.Folder.Text.Trim()
        Update-SamProductionStatus $P
        & $st.Load
        $rtb = $st.ChecksBox; $rtb.Clear()
        $list = @(Get-SamCollectionCheckChecks -Plan $P)
        foreach ($c in $list) {
            $rtb.SelectionStart = $rtb.TextLength
            $rtb.SelectionColor = switch ($c.Level) { 'Error' { [System.Drawing.Color]::Firebrick } 'Warning' { [System.Drawing.Color]::DarkOrange } default { [System.Drawing.Color]::DimGray } }
            $rtb.AppendText($(switch ($c.Level) { 'Error' { 'MUST FIX: ' } 'Warning' { 'Check: ' } default { 'Note: ' } }) + $c.Text + "`r`n")
        }
        $st.CreateButton.Enabled = [bool](@(Get-SamProductionCreates $P).Count)
        return @($list | Where-Object { $_.Level -eq 'Error' }).Count
    }.GetNewClosure()
    $st.TryCreate = { return ((& $st.Refresh) -eq 0 -and @(Get-SamProductionCreates $st.Plan).Count -gt 0) }.GetNewClosure()

    foreach ($ctl in @($txtPrefix, $txtPat, $txtFolder, $cboEv)) { $ctl.Add_Leave({ Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) } }.GetNewClosure()) }
    $cboEv.Add_SelectedIndexChanged({ if (-not $st.Loading) { Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) } } }.GetNewClosure())
    $g.Add_CellValueChanged({
        param($s, $e)
        if ($st.Loading -or $e.RowIndex -lt 0 -or $e.ColumnIndex -ne 0) { return }
        @($st.Plan.Rows)[$e.RowIndex].Use = [bool]$s.Rows[$e.RowIndex].Cells[0].Value
        Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) }
    }.GetNewClosure())
    $btnGo.Add_Click({
        Invoke-SamSafe 'Create collections' {
            if (& $st.TryCreate) { $st.Form.DialogResult = [System.Windows.Forms.DialogResult]::OK }
            else { [System.Media.SystemSounds]::Beep.Play() }
        }
    }.GetNewClosure())

    [void](& $st.Refresh)
    return @{ Form = $dlg; State = $st }
}
