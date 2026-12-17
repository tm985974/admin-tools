# SAM_UpdateWizard.psm1   (LITE TIER)
#
# Software tab > right-click > "Create Application Update..." (SAM_UpdatePlan does the work):
#   1. the application is read from SCCM
#   2. pick the new installer (MSI / EXE / PS1 ...): its version is read from the file
#   3. one window, current vs new:
#        Settings   - version, detection version, name, content folder, commands, detection script
#        Files      - every file of the current content folder; the old installer unticked,
#                     the new installer added in the same sub folder
#        References - lines in the ticked text files (wrapper scripts ...) that name the old
#                     installer, version or ProductCode, each with its own tick
#   4. Create... -> the command window (the exact PowerShell) -> folder made, files copied,
#      new installer added, references edited, application created (same SCCM folder and icon),
#      optional supersedence and content distribution.

function Invoke-SamAppUpdate {
    param([string]$AppName)
    $S = $global:SAM
    if (-not $AppName) { return }
    Write-SamLog "[$AppName] Create Application Update: reading the application"
    $cur = Get-SamAppForUpdate -AppName $AppName
    if (@($cur.Blockers).Count) {
        foreach ($b in $cur.Blockers) { Write-SamLog "  $b" -Level Warning }
        [void][System.Windows.Forms.MessageBox]::Show((Get-SamOwnerForm),
            "This application cannot be updated here yet:`r`n`r`n" + (($cur.Blockers | ForEach-Object { "  - $_" }) -join "`r`n"),
            'Create Application Update', 'OK', 'Information')
        return
    }

    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Title = "New installer for $AppName"
    $ofd.Filter = 'Installers and scripts (*.msi;*.exe;*.msp;*.msix;*.ps1;*.cmd;*.bat;*.vbs)|*.msi;*.exe;*.msp;*.msix;*.ps1;*.cmd;*.bat;*.vbs|All files (*.*)|*.*'
    try {
        $parent = [IO.Path]::GetDirectoryName(([string]$cur.Config.DeploymentType.ContentLocation).TrimEnd('\'))
        if ($parent -and [IO.Directory]::Exists($parent)) { $ofd.InitialDirectory = $parent }
    } catch { }
    try { if ($ofd.ShowDialog((Get-SamOwnerForm)) -ne [System.Windows.Forms.DialogResult]::OK) { Write-SamLog '  Cancelled (no installer picked).'; return } ; $file = $ofd.FileName }
    finally { $ofd.Dispose() }

    $plan = Measure-SamStep '  Analyse the current content and the new installer' { New-SamUpdatePlan -Current $cur -InstallerPath $file }
    Write-SamLog ("  New installer {0}: version {1} ({2}); old installer: {3}; launcher: {4}" -f $plan.Installer.Name,
        $(if ($plan.NewVersion) { $plan.NewVersion } else { '?' }), $(if ($plan.Installer.VersionSource) { $plan.Installer.VersionSource } else { 'not found - type it' }),
        $(if ($plan.OldInstallerRel) { $plan.OldInstallerRel } else { 'not found' }), $(if ($plan.Launcher) { $plan.Launcher } else { 'none' }))

    if (-not (Show-SamUpdateDialog -Plan $plan)) { Write-SamLog '  Cancelled.'; if ($plan.IconFile) { try { [IO.File]::Delete($plan.IconFile) } catch { } }; return }

    $newCfg = New-SamUpdatedConfig -Plan $plan
    $copied = @($plan.Files | Where-Object { $_.Copy }).Count
    $edits = @($plan.Hits | Where-Object { $_.Apply }).Count
    $lines = @(
        "Current:  $($plan.OldName)"
        "New:      $(([string]$plan.NewName).Trim())   (version $($plan.NewVersion))"
        "Folder:   $(([string]$plan.NewContent).Trim())   ($copied file(s), $edits reference edit(s))"
    )
    if ($plan.Supersede) { $lines += 'Supersedes the current version (no uninstall first)' }
    if ($plan.Distribute -and $S.Settings.DPGroup) { $lines += "Content distributed to '$($S.Settings.DPGroup)'" }
    if (-not (Confirm-SamBatch 'Create Application Update' 'Create the new folder and application?' $lines -Code (Get-SamUpdateCommandText -Plan $plan -NewConfig $newCfg))) {
        Write-SamLog '  Cancelled.'; return
    }
    $ok = Invoke-SamUpdatePlan -Plan $plan -NewConfig $newCfg
    Invoke-SamAfterSccmChange
    if ($ok) {
        Write-SamLog "Create Application Update finished: $(([string]$plan.NewName).Trim())" -Level Success
        foreach ($n in @($plan.NotCopied)) { Write-SamLog "  Reminder - $n" -Level Warning }
    }
}

# Shows the window. $true = Create was clicked and every check passed.
function Show-SamUpdateDialog {
    param($Plan)
    $ui = New-SamUpdateDialog -Plan $Plan
    try { return ($ui.Form.ShowDialog((Get-SamOwnerForm)) -eq [System.Windows.Forms.DialogResult]::OK) }
    finally { $ui.Form.Dispose() }
}

# Builds the window (not shown) and returns @{ Form; State }. State holds the
# controls and the handlers (Apply, Collect, Refresh, TryCreate) so tests can run them.
function New-SamUpdateDialog {
    param($Plan)
    $S = $global:SAM
    $mono = New-Object System.Drawing.Font('Consolas', 9)
    $st = @{ Plan = $Plan; Boxes = @{}; Loading = $false }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Create Application Update - $($Plan.OldName)"
    $dlg.Size = New-Object System.Drawing.Size(1320, 900)
    $dlg.MinimumSize = New-Object System.Drawing.Size(900, 600)
    $dlg.StartPosition = 'CenterParent'
    $dlg.MinimizeBox = $false
    $dlg.ShowInTaskbar = $false
    $st.Form = $dlg

    # ---- top: what was picked
    $head = New-Object System.Windows.Forms.Label
    $head.Dock = 'Top'; $head.Height = 48; $head.Padding = New-Object System.Windows.Forms.Padding(10, 6, 10, 0)
    $head.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $i = $Plan.Installer
    $vtxt = if ($Plan.NewVersion) { "version $($Plan.NewVersion) (the $($Plan.VersionLabel))" } else { 'version not found in the file - type it below' }
    $head.Text = "Current: $($Plan.OldName)    ->    new installer: $($i.Name)  [$($i.Type), $vtxt" + $(if ($i.ProductCode) { ", ProductCode $($i.ProductCode)" } else { '' }) + ']' +
                 "`r`nRuns: " + $(if ($Plan.Launcher) { "$($Plan.Launcher) (launcher script, copied and kept)" } else { 'the installer directly' }) +
                 "    Old installer: " + $(if ($Plan.OldInstallerRel) { $Plan.OldInstallerRel } else { 'NOT FOUND - see Files' })

    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = 'Fill'
    $pgSet = New-Object System.Windows.Forms.TabPage '1. Settings'
    $pgFiles = New-Object System.Windows.Forms.TabPage '2. Files'
    $pgRefs = New-Object System.Windows.Forms.TabPage '3. References'
    $tabs.TabPages.AddRange(@($pgSet, $pgFiles, $pgRefs))
    $st.Tabs = $tabs

    # ---- Settings page: label | current (read-only) | new (editable)
    $pgSet.AutoScroll = $true
    $colW = 470; $xCur = 170; $xNew = $xCur + $colW + 12
    $y = 8
    $h1 = New-Object System.Windows.Forms.Label; $h1.Text = 'Current'; $h1.Location = New-Object System.Drawing.Point($xCur, $y); $h1.AutoSize = $true
    $h2 = New-Object System.Windows.Forms.Label; $h2.Text = 'New (edit if needed)'; $h2.Location = New-Object System.Drawing.Point($xNew, $y); $h2.AutoSize = $true
    foreach ($h in @($h1, $h2)) { $h.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold); $pgSet.Controls.Add($h) }
    $y += 24
    $rows = @(
        @{ Key = 'NewVersion';    Label = 'Software version';     Old = $Plan.OldVersion;       Lines = 1; Width = 200 }
        @{ Key = 'DetectVersion'; Label = 'Detection version';    Old = $Plan.OldDetectVersion; Lines = 1; Width = 200 }
        @{ Key = 'NewName';       Label = 'Application name';     Old = $Plan.OldName;          Lines = 1 }
        @{ Key = 'NewDtName';     Label = 'Deployment type name'; Old = $Plan.OldDtName;        Lines = 1 }
        @{ Key = 'NewContent';    Label = 'Content folder';       Old = $Plan.OldContent;       Lines = 1 }
        @{ Key = 'Install';       Label = 'Install command';      Old = $Plan.OldInstall;       Lines = 2 }
        @{ Key = 'Uninstall';     Label = 'Uninstall command';    Old = $Plan.OldUninstall;     Lines = 2 }
        @{ Key = 'Repair';        Label = 'Repair command';       Old = $Plan.OldRepair;        Lines = 2 }
        @{ Key = 'Detection';     Label = 'Detection script';     Old = $Plan.OldDetection;     Lines = 22 }
    )
    foreach ($r in $rows) {
        $h = 6 + 16 * [int]$r.Lines
        if ($r.Lines -eq 1) { $h = 23 }
        $lab = New-Object System.Windows.Forms.Label
        $lab.Text = $r.Label + ':'; $lab.Location = New-Object System.Drawing.Point(8, ($y + 3)); $lab.AutoSize = $true
        $old = New-Object System.Windows.Forms.TextBox
        $old.ReadOnly = $true; $old.Text = ConvertTo-SamCrLf ([string]$r.Old)
        $new = New-Object System.Windows.Forms.TextBox
        foreach ($t in @($old, $new)) {
            $t.Font = $mono; $t.Multiline = ($r.Lines -gt 1); $t.WordWrap = $false
            if ($r.Lines -gt 1) { $t.ScrollBars = 'Both' }
            $t.Size = New-Object System.Drawing.Size($(if ($r.Width) { [int]$r.Width } else { $colW }), $h)
        }
        $old.Location = New-Object System.Drawing.Point($xCur, $y)
        $new.Location = New-Object System.Drawing.Point($xNew, $y)
        $pgSet.Controls.AddRange(@($lab, $old, $new))
        $st.Boxes[$r.Key] = $new
        if ($r.Key -eq 'NewVersion') {
            $btnApply = New-SamButton 'Apply version' 130 $global:SamClrInfo
            $btnApply.Location = New-Object System.Drawing.Point(($xNew + 210), ($y - 4))
            $pgSet.Controls.Add($btnApply)
            $st.ApplyButton = $btnApply
            # Every version the new file offers (file / product version ...): picking one applies it
            $cboVer = New-Object System.Windows.Forms.ComboBox
            $cboVer.DropDownStyle = 'DropDownList'; $cboVer.Width = 300
            $cboVer.Location = New-Object System.Drawing.Point(($xNew + 346), $y)
            foreach ($cv in @($Plan.VersionCandidates)) { [void]$cboVer.Items.Add(('{0}   ({1})' -f $cv.Value, $cv.Label)) }
            if (-not $cboVer.Items.Count) { [void]$cboVer.Items.Add('(no version in the file - type it)'); $cboVer.Enabled = $false }
            $pgSet.Controls.Add($cboVer)
            $st.VersionList = $cboVer
        }
        if ($r.Key -eq 'DetectVersion') {
            $ld = New-Object System.Windows.Forms.Label
            $ld.AutoSize = $true; $ld.ForeColor = [System.Drawing.Color]::DimGray
            $ld.Location = New-Object System.Drawing.Point(($xNew + 210), ($y + 3))
            $ld.Text = $(if ($Plan.DetectIsTemplate) { 'the $displayversion line of the detection script (exact match with DisplayVersion in the registry)' } else { '(the detection script has no $displayversion line - edit it below)' })
            $pgSet.Controls.Add($ld)
            if (-not $Plan.DetectIsTemplate) { $new.Enabled = $false }
        }
        $y += $h + 8
    }

    # ---- Files page
    $lblF = New-Object System.Windows.Forms.Label
    $lblF.Dock = 'Top'; $lblF.Height = 36; $lblF.Padding = New-Object System.Windows.Forms.Padding(6, 4, 6, 0)
    $lblF.Text = "Ticked files are copied from $($Plan.OldContent) to the new folder (sub folders kept). The old installer is unticked; the new installer (last row) goes in its sub folder. Untick anything else that belongs to the old version only."
    $gF = New-SamCheckGrid -Columns @(
        @{ Name = 'Copy'; Header = 'Copy'; Check = $true; Width = 50 },
        @{ Name = 'Rel'; Header = 'File'; Fill = 55 },
        @{ Name = 'SizeKB'; Header = 'KB'; Width = 80 },
        @{ Name = 'Note'; Header = 'Note'; Fill = 45 })
    $pgFiles.Controls.Add($gF); $pgFiles.Controls.Add($lblF)
    $st.FilesGrid = $gF

    # ---- References page
    $lblR = New-Object System.Windows.Forms.Label
    $lblR.Dock = 'Top'; $lblR.Height = 50; $lblR.Padding = New-Object System.Windows.Forms.Padding(6, 4, 6, 0)
    $lblR.Text = 'Lines in the ticked text files (wrapper scripts, .ini, .xml ...) that name the old installer file, an old version or the old ProductCode. Ticked lines are changed in the NEW copies only. ProductCode changes inside scripts are not ticked: a script that uninstalls the previous version by its code must keep the old code.'
    $gR = New-SamCheckGrid -Columns @(
        @{ Name = 'Apply'; Header = 'Change'; Check = $true; Width = 58 },
        @{ Name = 'File'; Header = 'File'; Width = 170 },
        @{ Name = 'Line'; Header = 'Line'; Width = 50 },
        @{ Name = 'Kind'; Header = 'What'; Width = 90 },
        @{ Name = 'Old'; Header = 'Current line'; Fill = 50 },
        @{ Name = 'New'; Header = 'New line'; Fill = 50 },
        @{ Name = 'Note'; Header = 'Note'; Width = 160 })
    $gR.Font = $mono
    $pgRefs.Controls.Add($gR); $pgRefs.Controls.Add($lblR)
    $st.RefsGrid = $gR

    # ---- bottom: checks, options, buttons
    $checks = New-Object System.Windows.Forms.RichTextBox
    $checks.Dock = 'Bottom'; $checks.Height = 96; $checks.ReadOnly = $true; $checks.BorderStyle = 'FixedSingle'
    $st.ChecksBox = $checks
    $foot = New-Object System.Windows.Forms.FlowLayoutPanel
    $foot.Dock = 'Bottom'; $foot.Height = 46; $foot.Padding = New-Object System.Windows.Forms.Padding(4, 6, 4, 0)
    $chkSup = New-Object System.Windows.Forms.CheckBox
    $chkSup.Text = 'Supersede the current version (it is not uninstalled first)'
    $chkSup.AutoSize = $true; $chkSup.Margin = New-Object System.Windows.Forms.Padding(6, 8, 12, 0); $chkSup.Checked = [bool]$Plan.Supersede
    $chkDist = New-Object System.Windows.Forms.CheckBox
    $chkDist.Text = 'Distribute the content to the DP group'
    $chkDist.AutoSize = $true; $chkDist.Margin = New-Object System.Windows.Forms.Padding(6, 8, 12, 0)
    $chkDist.Checked = [bool]$Plan.Distribute; $chkDist.Enabled = [bool]$S.Settings.DPGroup
    if ($S.Settings.DPGroup) { Set-AppToolTip -Control $chkDist -Text "Start-CMContentDistribution to '$($S.Settings.DPGroup)' after the application is created." }
    $btnCreate = New-SamButton 'Create' 120 $global:SamClrGood
    $btnCancel = New-SamButton 'Cancel' 100
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $chkNewer = New-Object System.Windows.Forms.CheckBox
    $chkNewer.Text = 'Detect this version or newer'
    $chkNewer.AutoSize = $true; $chkNewer.Margin = New-Object System.Windows.Forms.Padding(6, 8, 12, 0)
    $chkNewer.Checked = [bool]$Plan.OrNewer
    $chkNewer.Enabled = [bool]($Plan.DetectIsTemplate -and (Test-SamDetectionCanOrNewer $Plan.OldDetection))
    $foot.Controls.AddRange(@($btnCreate, $btnCancel, $chkNewer, $chkSup, $chkDist))
    $st.OrNewer = $chkNewer
    $dlg.CancelButton = $btnCancel
    $st.Supersede = $chkSup; $st.Distribute = $chkDist; $st.CreateButton = $btnCreate

    $dlg.Controls.Add($tabs)
    $dlg.Controls.Add($head)
    $dlg.Controls.Add($checks)
    $dlg.Controls.Add($foot)

    # ---- handlers (kept in $st so tests can run them)
    $st.Load = {
        $P = $st.Plan
        $st.Loading = $true
        try {
            foreach ($k in @($st.Boxes.Keys)) { $st.Boxes[$k].Text = ConvertTo-SamCrLf ([string]$P.$k) }
            $gf = $st.FilesGrid; $gf.Rows.Clear()
            foreach ($f in @($P.Files)) {
                $ix = $gf.Rows.Add(@([bool]$f.Copy, $f.Rel, $f.SizeKB, $f.Note))
                if ($f.IsNew) { $gf.Rows[$ix].Cells[0].ReadOnly = $true; $gf.Rows[$ix].DefaultCellStyle.BackColor = $global:SamClrGood }
                elseif (-not $f.Copy) { $gf.Rows[$ix].DefaultCellStyle.BackColor = $global:SamClrWarn }
            }
            & $st.LoadRefs
        }
        finally { $st.Loading = $false }
    }.GetNewClosure()
    $st.LoadRefs = {
        $P = $st.Plan
        $was = $st.Loading; $st.Loading = $true
        try {
            $gr = $st.RefsGrid; $gr.Rows.Clear()
            foreach ($h in @($P.Hits)) {
                $ix = $gr.Rows.Add(@([bool]$h.Apply, $h.File, $h.Line, $h.Kind, $h.Old.Trim(), $h.New.Trim(), $h.Note))
                if (-not $h.Apply) { $gr.Rows[$ix].DefaultCellStyle.BackColor = $global:SamClrWarn }
            }
            $st.Tabs.TabPages[2].Text = '3. References (' + @($P.Hits).Count + ')'
        }
        finally { $st.Loading = $was }
    }.GetNewClosure()
    # Text boxes and ticks -> the plan
    $st.Collect = {
        $P = $st.Plan
        foreach ($k in @($st.Boxes.Keys)) { $P.$k = $st.Boxes[$k].Text }
        $P.NewVersion = ([string]$P.NewVersion).Trim(); $P.DetectVersion = ([string]$P.DetectVersion).Trim()
        $P.Supersede = [bool]$st.Supersede.Checked
        $P.OrNewer = [bool]($st.OrNewer.Checked -and $st.OrNewer.Enabled)
        $P.Distribute = [bool]($st.Distribute.Checked -and $st.Distribute.Enabled)
    }.GetNewClosure()
    $st.Refresh = {
        $rtb = $st.ChecksBox
        $rtb.Clear()
        $list = @(Get-SamPlanChecks -Plan $st.Plan)
        if (-not $list.Count) { $list = @([pscustomobject]@{ Level = 'Info'; Text = 'No problems found. Check the three pages, then Create.' }) }
        foreach ($c in $list) {
            $rtb.SelectionStart = $rtb.TextLength
            $rtb.SelectionColor = switch ($c.Level) { 'Error' { [System.Drawing.Color]::Firebrick } 'Warning' { [System.Drawing.Color]::DarkOrange } default { [System.Drawing.Color]::DimGray } }
            $prefix = switch ($c.Level) { 'Error' { 'MUST FIX: ' } 'Warning' { 'Check: ' } default { 'Note: ' } }
            $rtb.AppendText($prefix + $c.Text + "`r`n")
        }
        return @($list | Where-Object { $_.Level -eq 'Error' }).Count
    }.GetNewClosure()
    $st.Apply = {
        $P = $st.Plan
        $prevNew = [string]$P.NewVersion; $prevDet = [string]$P.DetectVersion
        & $st.Collect
        # The detection version follows the software version unless it was changed on its own
        if ($P.DetectIsTemplate -and ($prevDet -eq $prevNew -or -not $P.DetectVersion) -and $st.Boxes['DetectVersion'].Text.Trim() -eq $prevDet) { $P.DetectVersion = $P.NewVersion }
        Update-SamPlanProposals $P
        & $st.Load
        [void](& $st.Refresh)
    }.GetNewClosure()
    $st.TryCreate = {
        & $st.Collect
        $errs = & $st.Refresh
        return ($errs -eq 0)
    }.GetNewClosure()

    if ($st.VersionList.Enabled) {
        $st.VersionList.Add_SelectionChangeCommitted({
            Invoke-SamSafe 'Version' {
                $cv = @($st.Plan.VersionCandidates)[$st.VersionList.SelectedIndex]
                if ($cv) { $st.Boxes['NewVersion'].Text = $cv.Value; & $st.Apply }
            }
        }.GetNewClosure())
    }
    $chkNewer.Add_CheckedChanged({
        if ($st.Loading) { return }
        Invoke-SamSafe 'Detect this version or newer' {
            & $st.Collect
            $st.Plan.Detection = Get-SamProposedDetection $st.Plan
            $st.Boxes['Detection'].Text = ConvertTo-SamCrLf ([string]$st.Plan.Detection)
            [void](& $st.Refresh)
        }
    }.GetNewClosure())
    $btnApply.Add_Click({ Invoke-SamSafe 'Apply version' { & $st.Apply } }.GetNewClosure())
    $btnCreate.Add_Click({
        Invoke-SamSafe 'Create' {
            if (& $st.TryCreate) { $st.Form.DialogResult = [System.Windows.Forms.DialogResult]::OK }
            else { [System.Media.SystemSounds]::Beep.Play() }
        }
    }.GetNewClosure())
    $gF.Add_CellValueChanged({
        param($s, $e)
        if ($st.Loading -or $e.RowIndex -lt 0 -or $e.ColumnIndex -ne 0) { return }
        Invoke-SamSafe 'Files' {
            $f = @($st.Plan.Files)[$e.RowIndex]
            $f.Copy = [bool]$s.Rows[$e.RowIndex].Cells[0].Value
            $s.Rows[$e.RowIndex].DefaultCellStyle.BackColor = $(if ($f.IsNew) { $global:SamClrGood } elseif ($f.Copy) { [System.Drawing.Color]::Empty } else { $global:SamClrWarn })
            & $st.Collect
            Update-SamPlanHits $st.Plan
            & $st.LoadRefs
            [void](& $st.Refresh)
        }
    }.GetNewClosure())
    $gR.Add_CellValueChanged({
        param($s, $e)
        if ($st.Loading -or $e.RowIndex -lt 0 -or $e.ColumnIndex -ne 0) { return }
        $h = @($st.Plan.Hits)[$e.RowIndex]
        $h.Apply = [bool]$s.Rows[$e.RowIndex].Cells[0].Value
        $s.Rows[$e.RowIndex].DefaultCellStyle.BackColor = $(if ($h.Apply) { [System.Drawing.Color]::Empty } else { $global:SamClrWarn })
    }.GetNewClosure())

    & $st.Load
    [void](& $st.Refresh)
    return @{ Form = $dlg; State = $st }
}

# Windows text boxes break lines only on CR LF; SCCM keeps detection scripts with LF only.
function ConvertTo-SamCrLf {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    return [regex]::Replace($Text, "\r\n|\r|\n", "`r`n")
}

# A grid with a tick column that commits at once. Columns: @{ Name; Header; Check; Width; Fill }.
function New-SamCheckGrid {
    param($Columns)
    $g = New-Object System.Windows.Forms.DataGridView
    $g.Dock = 'Fill'
    $g.AllowUserToAddRows = $false; $g.AllowUserToDeleteRows = $false; $g.AllowUserToResizeRows = $false
    $g.RowHeadersVisible = $false; $g.SelectionMode = 'FullRowSelect'; $g.MultiSelect = $false
    $g.AutoSizeColumnsMode = 'None'
    $g.BackgroundColor = [System.Drawing.SystemColors]::Window
    foreach ($c in @($Columns)) {
        if ($c.Check) { $col = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn }
        else { $col = New-Object System.Windows.Forms.DataGridViewTextBoxColumn; $col.ReadOnly = $true }
        $col.Name = $c.Name; $col.HeaderText = $c.Header
        $col.SortMode = 'NotSortable'
        if ($c.Fill) { $col.AutoSizeMode = 'Fill'; $col.FillWeight = [float]$c.Fill; $col.MinimumWidth = 80 }
        elseif ($c.Width) { $col.Width = [int]$c.Width }
        [void]$g.Columns.Add($col)
    }
    $g.Add_CurrentCellDirtyStateChanged({ param($s, $e) if ($s.IsCurrentCellDirty) { [void]$s.CommitEdit([System.Windows.Forms.DataGridViewDataErrorContexts]::Commit) } })
    return $g
}

# Software tab > Create New Software (the builder comes in a later version).
function Show-SamNewSoftwarePlaceholder {
    [void][System.Windows.Forms.MessageBox]::Show((Get-SamOwnerForm),
        "Create New Software (an application from scratch: pick the installer, silent switches, detection, behaviour and folder from lists) comes in the next version.`r`n`r`nTo update an existing application now: right-click it > Create Application Update...",
        'Create New Software', 'OK', 'Information')
}
