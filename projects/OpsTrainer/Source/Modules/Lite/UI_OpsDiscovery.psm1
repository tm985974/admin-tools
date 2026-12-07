# UI_OpsDiscovery.psm1   (LITE TIER)
#
# Discovery sub tab for one technology:
#   1. its settings for the active domain (Find automatically where possible)
#   2. a readiness line - can it run on THIS computer, and if not, why
#   3. Run discovery (read-only; the command window shows the whole script
#      first), Stop, Add a note, Save script as .ps1, Import output folder
#   4. the report: one readable page, each section with a bold title, what it
#      is and why it matters, marked DISCOVERED or ENTERED MANUALLY (notes).
# After a run the questions this technology can answer are filled in.

$script:OpsFields = @{
    AD      = @(@{ Key = 'OpsAdDomains'; Caption = 'Domains to look at'; Width = 300; Hint = 'blank = this environment''s Domain (or the current domain); several: comma separated' },
                @{ Key = 'OpsStaleDays'; Caption = 'Stale after (days)'; Width = 60; Hint = 'accounts idle this long count as stale (default 90)' })
    SCCM    = @(@{ Key = 'OpsCmSiteCode'; Caption = 'Site code'; Width = 70; Hint = 'three characters, e.g. P01' },
                @{ Key = 'OpsCmSiteServer'; Caption = 'Site server'; Width = 300; Hint = 'the SMS Provider / site server name' })
    Citrix  = @(@{ Key = 'OpsCtxAdminAddress'; Caption = 'Delivery Controller'; Width = 300; Hint = 'blank = this computer' })
    vCenter = @(@{ Key = 'OpsVcServers'; Caption = 'vCenter server(s)'; Width = 300; Hint = 'name(s) as you type them in the browser; the account is asked at each run' },
                @{ Key = 'OpsVcSnapshotDays'; Caption = 'Flag snapshots older than (days)'; Width = 60; Hint = 'default 3' })
}

function New-OpsDiscoveryView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page, [Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Code)
    $tech = Get-OpsTech -Code $Code
    $accent = Get-OpsAccent $Code
    $s = Get-OpsStyle
    $st = @{ App = $App; Page = $Page; Code = $Code; Platform = $tech.Platform; Run = $null; Stale = $true; Accent = $accent; Boxes = [ordered]@{} }

    # ---- settings card ----
    $card = New-Object System.Windows.Forms.Panel
    $card.Dock = 'Top'; $card.BackColor = $s.Card; $card.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
    $y = 8
    $cap = New-Object System.Windows.Forms.Label; $cap.Text = "What the $($tech.Tab) discovery needs for this domain"; $cap.AutoSize = $true
    $cap.Location = New-Object System.Drawing.Point(12, $y); $cap.Font = New-OpsFont -Style Bold; $cap.ForeColor = $accent
    $card.Controls.Add($cap); $y += 28
    foreach ($f in $script:OpsFields[$tech.Platform]) {
        $l = New-Object System.Windows.Forms.Label; $l.Text = $f.Caption; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point(12, ($y + 3))
        $t = New-Object System.Windows.Forms.TextBox; $t.Location = New-Object System.Drawing.Point(230, $y); $t.Width = $f.Width
        $h = New-Object System.Windows.Forms.Label; $h.Text = $f.Hint; $h.AutoSize = $true; $h.ForeColor = $s.Muted; $h.Location = New-Object System.Drawing.Point((240 + $f.Width), ($y + 3))
        $card.Controls.AddRange(@($l, $t, $h))
        $st.Boxes[$f.Key] = $t
        $y += 32
    }
    if ($tech.Platform -eq 'Citrix') {
        $chk = New-Object System.Windows.Forms.CheckBox; $chk.Text = 'StoreFront only (when this computer is a StoreFront server)'; $chk.AutoSize = $true
        $chk.Location = New-Object System.Drawing.Point(230, $y); $card.Controls.Add($chk); $st.StoreFront = $chk; $y += 30
    }
    $btnRow = New-Object System.Windows.Forms.FlowLayoutPanel; $btnRow.Location = New-Object System.Drawing.Point(226, $y); $btnRow.AutoSize = $true; $btnRow.WrapContents = $false
    $btnSaveSet = New-OpsButton 'Save settings' -App $App -Accent $accent
    $btnRow.Controls.Add($btnSaveSet)
    if ($tech.Platform -in 'SCCM', 'Citrix') { $btnFind = New-OpsButton 'Find automatically' -App $App -Accent $accent; $btnRow.Controls.Add($btnFind); $btnFind.Add_Click({ Find-OpsSettingsFromTab -State $st }.GetNewClosure()) }
    $card.Controls.Add($btnRow); $y += 40
    $ready = New-Object System.Windows.Forms.Label; $ready.Location = New-Object System.Drawing.Point(12, $y); $ready.AutoSize = $true; $ready.MaximumSize = New-Object System.Drawing.Size(1100, 0)
    $card.Controls.Add($ready); $y += 26
    $card.Height = $y + 30
    $st.Ready = $ready; $st.Card = $card

    # ---- actions ----
    $actions = New-Object System.Windows.Forms.FlowLayoutPanel
    $actions.Dock = 'Top'; $actions.Height = 46; $actions.Padding = New-Object System.Windows.Forms.Padding(0, 8, 0, 0); $actions.WrapContents = $false
    $btnRun = New-OpsButton 'Run discovery' -App $App -Accent $accent -Primary
    $btnStop = New-OpsButton 'Stop' -App $App -Accent $accent
    $btnNote = New-OpsButton 'Add a note...' -App $App -Accent $accent
    $btnSaveScript = New-OpsButton 'Save script as .ps1...' -App $App -Accent $accent
    $btnImport = New-OpsButton 'Import output folder...' -App $App -Accent $accent
    $btnOpen = New-OpsButton 'Open folder' -App $App -Accent $accent
    $actions.Controls.AddRange(@($btnRun, $btnStop, $btnNote, $btnSaveScript, $btnImport, $btnOpen))
    $gap = New-Object System.Windows.Forms.Panel; $gap.Dock = 'Top'; $gap.Height = 8

    $reader = New-OpsReader -App $App
    $Page.Controls.Add((New-OpsPadPanel -Content $reader -Pad 16))
    $Page.Controls.Add($actions)
    $Page.Controls.Add($gap)
    $Page.Controls.Add($card)
    $st.Reader = $reader; $st.BtnRun = $btnRun; $st.BtnStop = $btnStop; $st.BtnImport = $btnImport

    $timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 500
    $st.Timer = $timer
    $btnSaveSet.Add_Click({ Save-OpsSettingsFromTab -State $st; Update-OpsReadiness -State $st }.GetNewClosure())
    $btnRun.Add_Click({ Start-OpsDiscoveryFromView -State $st }.GetNewClosure())
    $btnStop.Add_Click({ if ($st.Run) { Stop-OpsDiscoveryRun -Run $st.Run; $st.App.SetStatus('Stopping ...', 'warn') } }.GetNewClosure())
    $btnNote.Add_Click({ Add-OpsNoteFromView -State $st }.GetNewClosure())
    $btnSaveScript.Add_Click({ Save-OpsDiscoveryScriptFromView -State $st }.GetNewClosure())
    $btnImport.Add_Click({ Import-OpsDiscoveryFromView -State $st }.GetNewClosure())
    $btnOpen.Add_Click({ Open-OpsDiscoveryFolderFromView -State $st }.GetNewClosure())
    $timer.Add_Tick({ Receive-OpsDiscoveryViewTick -State $st }.GetNewClosure())
    $Page.Add_Disposed({ try { $timer.Stop(); $timer.Dispose() } catch { } }.GetNewClosure())

    $st.Reload = { Import-OpsDiscoveryView -State $st }.GetNewClosure()
    Register-OpsView -State $st
    $Page.Add_VisibleChanged({ if ($Page.Visible -and $st.Stale -and -not $st.Run) { $st.Stale = $false; & $st.Reload } }.GetNewClosure())
    Set-OpsDiscoveryViewButtons -State $st
}

function Import-OpsDiscoveryView {
    # Settings into the boxes, readiness, and the report.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    if ($State.Run) { return }
    $App = $State.App
    $set = Get-OpsDomainSettings -App $App
    foreach ($k in $State.Boxes.Keys) { $State.Boxes[$k].Text = [string]$set[$k] }
    if ($State.StoreFront) { $State.StoreFront.Checked = ([string]$set['OpsCtxStoreFrontOnly'] -eq 'True') }
    Update-OpsReadiness -State $State
    Show-OpsDiscoveryReport -State $State
}

function Get-OpsSettingsFromTab {
    param([hashtable]$State)
    $h = @{}
    foreach ($k in $State.Boxes.Keys) { $h[$k] = $State.Boxes[$k].Text.Trim() }
    if ($h.ContainsKey('OpsCmSiteCode')) { $h['OpsCmSiteCode'] = $h['OpsCmSiteCode'].ToUpper() }
    if ($State.StoreFront) { $h['OpsCtxStoreFrontOnly'] = $(if ($State.StoreFront.Checked) { 'True' } else { 'False' }) }
    return $h
}

function Save-OpsSettingsFromTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $h = Get-OpsSettingsFromTab -State $State
    foreach ($k in 'OpsStaleDays', 'OpsVcSnapshotDays') {
        if ($h.ContainsKey($k) -and $h[$k]) { $n = 0; if (-not [int]::TryParse($h[$k], [ref]$n) -or $n -lt 1) { $App.SetStatus('Day counts are whole numbers (e.g. 90).', 'warn'); return $false } }
    }
    if ($h['OpsCmSiteCode'] -and $h['OpsCmSiteCode'] -notmatch '^[A-Z0-9]{3}$') { $App.SetStatus('The SCCM site code is three letters / digits (e.g. P01).', 'warn'); return $false }
    try { Save-OpsDomainSettings -App $App -Values $h; $App.SetStatus("Settings saved for $(Get-OpsEnvKey -App $App).", 'ok'); return $true }
    catch { $App.SetStatus("Settings not saved: $($_.Exception.Message)", 'error'); return $false }
}

function Update-OpsReadiness {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $s = Get-OpsStyle
    $chk = Test-OpsDiscoveryReady -App $State.App -Platform $State.Platform -Settings (Get-OpsSettingsFromTab -State $State)
    if ($chk.Ready) {
        $State.Ready.ForeColor = $s.Green
        $State.Ready.Text = 'Ready to run on this computer.' + $(if (@($chk.Notes).Count) { '   Note: ' + (@($chk.Notes) -join '  ') } else { '' })
    } else {
        $State.Ready.ForeColor = $s.Orange
        $State.Ready.Text = 'Before it can run here:  ' + (@($chk.Problems) -join '   ')
    }
    $State.Check = $chk
}

function Show-OpsDiscoveryReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $frm = $State.Page.FindForm(); if ($frm) { $frm.Cursor = 'WaitCursor' }
    try { $State.Reader.Rtf = New-OpsPlatformReport -App $App -Code $State.Code }
    catch {
        $App.Log('ERROR', 'Report', "$($State.Platform): $($_.Exception.ToString())")
        $State.Reader.Text = "The report could not be built: $($_.Exception.Message)`r`nDetails are in Session.log."
    }
    finally { if ($frm) { $frm.Cursor = 'Default' } }
}

function Set-OpsDiscoveryViewButtons {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $busy = [bool]$State.Run
    $State.BtnRun.Enabled = -not $busy; $State.BtnStop.Enabled = $busy; $State.BtnImport.Enabled = -not $busy
}

function Find-OpsSettingsFromTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $code = Get-OpsDetectCode -Platform $State.Platform
    $res = Invoke-AppCommand -App $App -Title "Find the $($State.Platform) settings" -Code $code -Kind Read -RunLabel 'Look' `
        -Summary 'Read-only: looks at this computer (and AD) for the settings. Nothing is changed.'
    if (-not $res.Ran) { return }
    $found = @($res.Output | Where-Object { $_ -and $_.PSObject.Properties['Server'] -and [string]$_.Server })
    if (-not $found.Count) { $App.SetStatus('Nothing found on this computer - type the settings in.', 'warn'); return }
    $best = $found[0]
    if ($State.Platform -eq 'SCCM') {
        $withCode = @($found | Where-Object { $_.SiteCode })
        if ($withCode.Count) { $best = $withCode[0] }
        if ($best.SiteCode) { $State.Boxes['OpsCmSiteCode'].Text = [string]$best.SiteCode }
        $State.Boxes['OpsCmSiteServer'].Text = [string]$best.Server
    } else { $State.Boxes['OpsCtxAdminAddress'].Text = [string]$best.Server }
    $list = (@($found | ForEach-Object { "$($_.From): $(if ($_.PSObject.Properties['SiteCode'] -and $_.SiteCode) { "$($_.SiteCode) / " })$($_.Server)" }) | Select-Object -Unique) -join "`r`n"
    Show-OpsMessage -Title 'Found' -Text "Filled in from $($best.From). Everything found:`r`n`r`n$list`r`n`r`nCheck it, then press Save settings."
    Update-OpsReadiness -State $State
}

function Start-OpsDiscoveryFromView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    if ($State.Run) { return }
    if (-not (Save-OpsSettingsFromTab -State $State)) { return }
    Update-OpsReadiness -State $State
    if (-not $State.Check.Ready) {
        Show-OpsMessage -Title 'Not ready to run' -Icon Warning -Text ("The $($State.Platform) discovery cannot run on this computer yet:`r`n`r`n- " + (@($State.Check.Problems) -join "`r`n- "))
        return
    }
    $plat = $State.Platform
    $params = (Get-OpsDiscoveryParams -App $App -Platform $plat).Params
    if ($plat -eq 'vCenter') {
        $cred = Read-OpsCredential -Title 'vCenter account' -Message 'A read-only vCenter account. Used for this run only - never saved or logged.' -App $App
        if (-not $cred) { $App.SetStatus('Cancelled - no account given.', 'warn'); return }
        $params['Credential'] = $cred
    }
    $envKey = Get-OpsEnvKey -App $App
    $code = Get-OpsDiscoveryCommandText -Platform $plat -Params $params
    $summary = "Read-only discovery for $envKey. Runs in the background; the window stays usable. Output stays in the data folder."
    if (-not (Confirm-AppCommand -App $App -Title "Run $(Get-OpsDiscoveryScriptName -Platform $plat)" -Code $code -Summary $summary -Kind Read -Always)) { return }
    try {
        $out = New-OpsRunFolder -App $App -Platform $plat
        $State.Run = Start-OpsDiscoveryRun -App $App -Platform $plat -Params $params -OutPath $out
    }
    catch { $App.Log('ERROR', 'Discovery', "start failed: $($_.Exception.Message)"); $App.SetStatus("Could not start: $($_.Exception.Message)", 'error'); $State.Run = $null; return }
    $App.LogAction("Discovery: started $plat for $envKey -> $out")
    $State.Reader.Clear()
    $State.Reader.Font = New-Object System.Drawing.Font('Consolas', 9.5)
    $State.Reader.AppendText("Running $(Get-OpsDiscoveryScriptName -Platform $plat) for $envKey - started $((Get-Date).ToString('HH:mm:ss')).`r`nThe report appears here when it finishes. You can keep working in other tabs.`r`n`r`n")
    $App.SetStatus("$($State.Platform) discovery running ...", 'info')
    Set-OpsDiscoveryViewButtons -State $State
    $State.Timer.Start()
}

function Receive-OpsDiscoveryViewTick {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $run = $State.Run
    if (-not $run) { $State.Timer.Stop(); return }
    $lines = @(Receive-OpsDiscoveryRun -Run $run)
    if ($lines.Count) { $State.Reader.AppendText(($lines -join "`r`n") + "`r`n") }
    if (-not (Test-OpsDiscoveryRunDone -Run $run)) { return }
    $State.Timer.Stop()
    $result = Complete-OpsDiscoveryRun -Run $run
    $State.Run = $null
    $State.Reader.Font = New-OpsFont
    $filled = 0
    try { $filled = Update-OpsAutoAnswers -App $State.App } catch { $State.App.Log('WARN', 'Answers', $_.Exception.Message) }
    $level = $(if ($result -eq 'Completed') { 'ok' } elseif ($result -like 'Failed*') { 'error' } else { 'warn' })
    $State.App.SetStatus("$($run.Platform) discovery: $result" + $(if ($filled) { "  -  $filled question(s) answered from it." } else { '' }), $level)
    $State.App.Log($(if ($level -eq 'error') { 'WARN' } else { 'INFO' }), 'Discovery', "$($run.Platform) $result -> $($run.OutPath)")
    Set-OpsDiscoveryViewButtons -State $State
    $State.Stale = $true
    Set-OpsViewsStale
}

function Add-OpsNoteFromView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App; $s = Get-OpsStyle
    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'Add a note'; $f.StartPosition = 'CenterParent'; $f.ClientSize = New-Object System.Drawing.Size(560, 320); $f.BackColor = $s.Paper; $f.Font = New-OpsFont
    $l = New-Object System.Windows.Forms.Label; $l.Text = "A note for $((Get-OpsTech -Code $State.Code).Tab) in $(Get-OpsEnvKey -App $App) - it shows on the report as entered manually."
    $l.Location = New-Object System.Drawing.Point(12, 10); $l.Size = New-Object System.Drawing.Size(536, 40); $l.ForeColor = $s.Muted
    $t = New-Object System.Windows.Forms.TextBox; $t.Multiline = $true; $t.ScrollBars = 'Vertical'; $t.AcceptsReturn = $true
    $t.Location = New-Object System.Drawing.Point(12, 54); $t.Size = New-Object System.Drawing.Size(536, 210); $t.Anchor = 'Top, Left, Right, Bottom'
    $ok = New-OpsButton 'Save note' -App $App -Accent $State.Accent -Primary; $ok.Location = New-Object System.Drawing.Point(350, 276)
    $cancel = New-OpsButton 'Cancel' -App $App -Accent $State.Accent; $cancel.Location = New-Object System.Drawing.Point(460, 276); $cancel.DialogResult = 'Cancel'
    $f.Controls.AddRange(@($l, $t, $ok, $cancel)); $f.CancelButton = $cancel
    $ok.Add_Click({ if ($t.Text.Trim()) { $f.DialogResult = 'OK' } }.GetNewClosure())
    try {
        if ($f.ShowDialog() -ne 'OK') { return }
        Add-OpsNote -App $App -Code $State.Code -Text $t.Text.Trim()
        $App.LogAction("Discovery: note added for $($State.Code)")
        $App.SetStatus('Note saved.', 'ok')
    }
    catch { $App.SetStatus("Note not saved: $($_.Exception.Message)", 'error') }
    finally { $f.Dispose() }
    Show-OpsDiscoveryReport -State $State
}

function Save-OpsDiscoveryScriptFromView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $plat = $State.Platform
    $name = Get-OpsDiscoveryScriptName -Platform $plat
    $dir = Get-OpsPath -App $App 'Scripts'
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Title = "Save $name"; $dlg.FileName = $name; $dlg.InitialDirectory = $dir
    $dlg.Filter = 'PowerShell script (*.ps1)|*.ps1'; $dlg.OverwritePrompt = $true
    try { if ($dlg.ShowDialog() -ne 'OK') { return }; $path = $dlg.FileName } finally { $dlg.Dispose() }
    $text = (Get-OpsDiscoveryScript -Platform $plat) -replace "`r?`n", "`r`n"
    $code = "# Save the read-only $name for running on another computer`r`n" +
            "`$text = @'`r`n$text`r`n'@`r`n" +
            "[System.IO.File]::WriteAllText(" + (Format-AppCommandValue $path) + ", `$text, (New-Object System.Text.UTF8Encoding(`$true)))"
    $res = Invoke-AppCommand -App $App -Title "Save $name" -Code $code -Kind Change -RunLabel 'Save' `
        -Summary 'Run it there with Windows PowerShell 5.1 (it writes a Discovery folder beside itself), then copy that folder back and use Import output folder.'
    if (-not $res.Ran) { return }
    if (@($res.Errors).Count) { $App.SetStatus("Not saved: $(@($res.Errors)[0])", 'error'); return }
    $App.LogAction("Discovery: saved $name to $path")
    $App.SetStatus("Saved $path.", 'ok')
}

function Import-OpsDiscoveryFromView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $plat = $State.Platform
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "The output folder of $(Get-OpsDiscoveryScriptName -Platform $plat) from another computer (the folder with the CSV files)."
    $dlg.ShowNewFolderButton = $false
    try { if ($dlg.ShowDialog() -ne 'OK') { return }; $src = $dlg.SelectedPath } finally { $dlg.Dispose() }
    if (-not @(Get-ChildItem -LiteralPath $src -Recurse -File -Include *.csv, *.txt -ErrorAction SilentlyContinue).Count) { $App.SetStatus("No CSV or TXT files in $src - nothing to import.", 'warn'); return }
    $dest = New-OpsRunFolder -App $App -Platform $plat -Suffix '_imported'
    $res = Invoke-AppCommand -App $App -Title 'Import output folder' -Code (Get-OpsImportCommandText -Source $src -Destination $dest) -Kind Change -RunLabel 'Import' `
        -Summary "Copies the files into Ops Trainer's data folder for $(Get-OpsEnvKey -App $App) / $plat."
    if (-not $res.Ran) { try { Remove-Item -LiteralPath $dest -Force -Recurse } catch { }; return }
    if (@($res.Errors).Count) { $App.SetStatus("Import problem: $(@($res.Errors)[0])", 'error') }
    Write-OpsRunInfo -Path $dest -Info ([ordered]@{
        Platform = $plat; Environment = (Get-OpsEnvKey -App $App); Script = (Get-OpsDiscoveryScriptName -Platform $plat)
        Parameters = @{}; Computer = '(imported)'; StartedUtc = (Get-OpsUtcNow); FinishedUtc = (Get-OpsUtcNow); Result = "Imported from $src"
        App = 'Ops Trainer ' + $App.Version
    })
    $App.LogAction("Discovery: imported $src -> $dest")
    try { [void](Update-OpsAutoAnswers -App $App) } catch { }
    if (-not @($res.Errors).Count) { $App.SetStatus("Imported into $dest.", 'ok') }
    Set-OpsViewsStale
}

function Open-OpsDiscoveryFolderFromView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $run = Get-OpsLatestRun -App $App -Platform $State.Platform
    $path = $(if ($run) { $run.Path } else { Get-OpsDiscoveryRoot -App $App })
    if (-not (Test-Path -LiteralPath $path)) { [void](New-Item -ItemType Directory -Path $path -Force) }
    [void](Invoke-AppCommand -App $App -Title 'Open folder' -Code ("Invoke-Item -LiteralPath " + (Format-AppCommandValue $path)) -Kind Read)
}
