# UI_Tab_Discovery.psm1   (LITE TIER)
#
# Discovery: run the read-only inventory scripts for the active domain. The
# command window shows the call and the whole script before anything runs. The
# run happens in the background (the window stays usable); its output is shown
# here and kept in run.log beside the CSVs in
#   <Data>\Discovery\<domain>\<Platform>\<yyyyMMdd_HHmm>
# Where the console cannot run (a Delivery Controller, a StoreFront server):
# Save script as .ps1, run it there, and Import output folder.

function New-OpsDiscoveryTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )
    $st = @{ App = $App; Page = $Page; Run = $null; LastPath = @{} }

    $hdr = New-Object System.Windows.Forms.Label
    $hdr.Text = 'Discovery'; $hdr.Dock = 'Top'; $hdr.Height = 30
    Set-HeaderStyle -App $App -Label $hdr; $hdr.AutoSize = $false
    $sub = New-Object System.Windows.Forms.Label
    $sub.Dock = 'Top'; $sub.Height = 22; $sub.ForeColor = $App.Theme.Muted
    $sub.Text = 'Read-only inventory scripts (Get- / query commands only). Settings: Environment > Discovery. Output stays in the data folder - it holds account names, IPs and host names.'

    $list = New-Object System.Windows.Forms.ListBox
    $list.Dock = 'Left'; $list.Width = 150; $list.IntegralHeight = $false
    $list.Font = New-AppFont -App $App -Size ($App.Theme.FontSizePt + 1)
    foreach ($p in (Get-OpsPlatforms)) { [void]$list.Items.Add($p) }
    $gap = New-Object System.Windows.Forms.Panel; $gap.Dock = 'Left'; $gap.Width = 10

    $info = New-OpsTextBox -Multi -ReadOnly -App $App
    $info.Dock = 'Top'; $info.Height = 170
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = 'Top'; $flow.Height = 40; $flow.Padding = New-Object System.Windows.Forms.Padding(0, 4, 0, 0)
    $btnRun = $App.Theme.MakeButton('Run discovery')
    $btnStop = $App.Theme.MakeButton('Stop')
    $btnSave = $App.Theme.MakeButton('Save script as .ps1...')
    $btnImport = $App.Theme.MakeButton('Import output folder...')
    $btnOpen = $App.Theme.MakeButton('Open output folder')
    $btnResults = $App.Theme.MakeButton('Show in Results')
    $flow.Controls.AddRange(@($btnRun, $btnStop, $btnSave, $btnImport, $btnOpen, $btnResults))
    $log = New-OpsTextBox -Multi -ReadOnly -App $App
    $log.Dock = 'Fill'; $log.WordWrap = $false; $log.ScrollBars = 'Both'
    $log.Font = New-Object System.Drawing.Font($App.Theme.MonoFontName, $App.Theme.FontSizePt)
    $right = New-Object System.Windows.Forms.Panel; $right.Dock = 'Fill'
    $right.Controls.Add($log); $right.Controls.Add($flow); $right.Controls.Add($info)

    $Page.Controls.Add($right)
    $Page.Controls.Add($gap)
    $Page.Controls.Add($list)
    $Page.Controls.Add($sub)
    $Page.Controls.Add($hdr)

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 500
    $st.List = $list; $st.Info = $info; $st.Log = $log; $st.Timer = $timer
    $st.BtnRun = $btnRun; $st.BtnStop = $btnStop; $st.BtnSave = $btnSave; $st.BtnImport = $btnImport; $st.BtnOpen = $btnOpen

    $list.Add_SelectedIndexChanged({ Update-OpsDiscoveryInfo -State $st }.GetNewClosure())
    $btnRun.Add_Click({ Start-OpsDiscoveryFromTab -State $st }.GetNewClosure())
    $btnStop.Add_Click({ if ($st.Run) { Stop-OpsDiscoveryRun -Run $st.Run; $st.App.SetStatus('Stopping ...', 'warn') } }.GetNewClosure())
    $btnSave.Add_Click({ Save-OpsDiscoveryScriptFile -State $st }.GetNewClosure())
    $btnImport.Add_Click({ Import-OpsDiscoveryFolder -State $st }.GetNewClosure())
    $btnOpen.Add_Click({ Open-OpsDiscoveryFolder -State $st }.GetNewClosure())
    $btnResults.Add_Click({ Show-OpsResultsTab -App $st.App -Page $st.Page -Path ([string]$st.LastPath[[string]$st.List.SelectedItem]) }.GetNewClosure())
    $timer.Add_Tick({ Receive-OpsDiscoveryTick -State $st }.GetNewClosure())
    $Page.Add_VisibleChanged({ if ($Page.Visible) { Update-OpsDiscoveryInfo -State $st } }.GetNewClosure())
    $Page.Add_Disposed({ try { $timer.Stop(); $timer.Dispose() } catch { } }.GetNewClosure())
    Register-EnvironmentChangedHandler -Handler { param($a) if ($st.Page.Visible) { Update-OpsDiscoveryInfo -State $st } }.GetNewClosure()

    $list.SelectedIndex = 0
    $global:OpsDiscoveryState = $st
}

function Update-OpsDiscoveryInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $plat = [string]$State.List.SelectedItem
    if (-not $plat) { return }
    $name = Get-OpsDiscoveryScriptName -Platform $plat
    $meta = $null
    try { $meta = @((Read-OpsJson -Path (Get-OpsPath -App $App 'Config' 'DiscoveryScripts.json')).Scripts | Where-Object { $_.Script -eq $name })[0] } catch { }
    $p = Get-OpsDiscoveryParams -App $App -Platform $plat
    $nl = "`r`n"
    $t = "$name   -   domain: $(Get-OpsEnvKey -App $App)$nl"
    if ($meta) { $t += "Where to run:  $($meta.WhereToRun)${nl}Requirements:  $($meta.Requirements)${nl}Output:        $($meta.Output)$nl" }
    $t += $nl
    if (@($p.Missing).Count) { $t += "Fill in first (Environment > Discovery): $(@($p.Missing) -join ', ')$nl" }
    else {
        $call = Format-OpsCallText -Platform $plat -Params $p.Params
        if ($plat -eq 'vCenter') { $call += ' -Credential (asked when you run)' }
        $t += "Runs:  $call$nl"
    }
    $runs = @(Get-OpsRunFolders -App $App -EnvKey (Get-OpsEnvKey -App $App) -Platform $plat)
    if ($runs.Count) {
        $last = $runs[0]
        $State.LastPath[$plat] = $last.Path
        $res = ''
        try { $j = Read-OpsJson -Path (Join-Path $last.Path 'run.json'); if ($j) { $res = " - $($j.Result)" } } catch { }
        $t += "Last run:  $($last.Name)$res   ($($runs.Count) run(s) kept)"
    } else { $State.LastPath[$plat] = ''; $t += 'No runs yet for this domain.' }
    $State.Info.Text = $t
    Set-OpsDiscoveryButtons -State $State
}

function Set-OpsDiscoveryButtons {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $busy = [bool]$State.Run
    $State.BtnRun.Enabled = -not $busy
    $State.BtnStop.Enabled = $busy
    $State.BtnImport.Enabled = -not $busy
    $State.List.Enabled = -not $busy
}

function Start-OpsDiscoveryFromTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    if ($State.Run) { return }
    $plat = [string]$State.List.SelectedItem
    $p = Get-OpsDiscoveryParams -App $App -Platform $plat
    if (@($p.Missing).Count) { $App.SetStatus("Fill in Environment > Discovery first: $(@($p.Missing) -join ', ').", 'warn'); return }
    $params = $p.Params
    if ($plat -eq 'vCenter') {
        $cred = Read-OpsCredential -Title 'vCenter credential' -Message 'A read-only vCenter account. Used for this run only; never saved or logged.' -App $App
        if (-not $cred) { $App.SetStatus('Cancelled - no credential.', 'warn'); return }
        $params['Credential'] = $cred
    }
    $code = Get-OpsDiscoveryCommandText -Platform $plat -Params $params
    $summary = "Read-only discovery for $(Get-OpsEnvKey -App $App). Runs in the background; output goes to the data folder (Discovery\$(Get-OpsEnvKey -App $App)\$plat)."
    if (-not (Confirm-AppCommand -App $App -Title "Run $(Get-OpsDiscoveryScriptName -Platform $plat)" -Code $code -Summary $summary -Kind Read -Always)) { return }
    try {
        $out = New-OpsRunFolder -App $App -Platform $plat
        $State.Run = Start-OpsDiscoveryRun -App $App -Platform $plat -Params $params -OutPath $out
    }
    catch {
        $App.Log('ERROR', 'Discovery', "start failed: $($_.Exception.Message)")
        $App.SetStatus("Could not start: $($_.Exception.Message)", 'error')
        $State.Run = $null; return
    }
    $App.LogAction("Discovery: started $plat for $(Get-OpsEnvKey -App $App) -> $out")
    $State.LastPath[$plat] = $out
    $State.Log.Clear()
    $State.Log.AppendText("[$((Get-Date).ToString('HH:mm:ss'))] $(Format-OpsCallText -Platform $plat -Params $params)`r`n[output] $out`r`n")
    $App.SetStatus("$plat discovery running ...", 'info')
    Set-OpsDiscoveryButtons -State $State
    $State.Timer.Start()
}

function Receive-OpsDiscoveryTick {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $run = $State.Run
    if (-not $run) { $State.Timer.Stop(); return }
    $lines = @(Receive-OpsDiscoveryRun -Run $run)
    if ($lines.Count) { $State.Log.AppendText(($lines -join "`r`n") + "`r`n") }
    if (-not (Test-OpsDiscoveryRunDone -Run $run)) { return }
    $State.Timer.Stop()
    $result = Complete-OpsDiscoveryRun -Run $run
    if (@($run.Tail).Count) { $State.Log.AppendText((@($run.Tail) -join "`r`n") + "`r`n") }
    $State.Log.AppendText("[$((Get-Date).ToString('HH:mm:ss'))] $result`r`n")
    $State.Run = $null
    $level = $(if ($result -eq 'Completed') { 'ok' } elseif ($result -like 'Failed*') { 'error' } else { 'warn' })
    $State.App.SetStatus("$($run.Platform) discovery: $result", $level)
    $State.App.Log($(if ($level -eq 'error') { 'WARN' } else { 'INFO' }), 'Discovery', "$($run.Platform) $result -> $($run.OutPath)")
    if ($global:OpsResultsState) { $global:OpsResultsState.Stale = $true }
    Update-OpsDiscoveryInfo -State $State
}

function Save-OpsDiscoveryScriptFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $plat = [string]$State.List.SelectedItem
    $name = Get-OpsDiscoveryScriptName -Platform $plat
    $dir = Get-OpsPath -App $App 'Scripts'
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Title = "Save $name"; $dlg.FileName = $name; $dlg.InitialDirectory = $dir
    $dlg.Filter = 'PowerShell script (*.ps1)|*.ps1'; $dlg.OverwritePrompt = $true
    try { if ($dlg.ShowDialog() -ne 'OK') { return }; $path = $dlg.FileName } finally { $dlg.Dispose() }
    $text = (Get-OpsDiscoveryScript -Platform $plat) -replace "`r?`n", "`r`n"
    $code = "# Save the read-only $name (Ops Trainer copy) for running on another computer`r`n" +
            "`$text = @'`r`n$text`r`n'@`r`n" +
            "[System.IO.File]::WriteAllText(" + (Format-AppCommandValue $path) + ", `$text, (New-Object System.Text.UTF8Encoding(`$true)))"
    $res = Invoke-AppCommand -App $App -Title "Save $name" -Code $code -Kind Change -RunLabel 'Save' `
        -Summary "Run it there with PowerShell 5.1 (it writes a Discovery folder beside itself), then copy that output folder back and use Import output folder."
    if (-not $res.Ran) { return }
    if (@($res.Errors).Count) { $App.SetStatus("Not saved: $(@($res.Errors)[0])", 'error'); return }
    $App.LogAction("Discovery: saved $name to $path")
    $App.SetStatus("Saved $path - its output holds account names: keep it with the tool.", 'ok')
}

function Import-OpsDiscoveryFolder {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $plat = [string]$State.List.SelectedItem
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "The $plat output folder made by $(Get-OpsDiscoveryScriptName -Platform $plat) on another computer (the folder with the CSVs). It is copied into this domain's discovery runs."
    $dlg.ShowNewFolderButton = $false
    try { if ($dlg.ShowDialog() -ne 'OK') { return }; $src = $dlg.SelectedPath } finally { $dlg.Dispose() }
    if (-not @(Get-ChildItem -LiteralPath $src -Recurse -File -Include *.csv, *.txt -ErrorAction SilentlyContinue).Count) {
        $App.SetStatus("No CSV or TXT files in $src - nothing to import.", 'warn'); return
    }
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
    if (-not @($res.Errors).Count) { $App.SetStatus("Imported into $dest.", 'ok') }
    if ($global:OpsResultsState) { $global:OpsResultsState.Stale = $true }
    Update-OpsDiscoveryInfo -State $State
}

function Open-OpsDiscoveryFolder {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $plat = [string]$State.List.SelectedItem
    $path = [string]$State.LastPath[$plat]
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { $path = Get-OpsDiscoveryRoot -App $App }
    if (-not (Test-Path -LiteralPath $path)) { [void](New-Item -ItemType Directory -Path $path -Force) }
    [void](Invoke-AppCommand -App $App -Title 'Open output folder' -Code ("Invoke-Item -LiteralPath " + (Format-AppCommandValue $path)) -Kind Read)
}

function Show-OpsResultsTab {
    # Switch to the Results tab, optionally selecting a run folder.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] $Page, [string]$Path = '')
    $tabs = $Page.Parent
    if (-not $tabs) { return }
    foreach ($tp in $tabs.TabPages) {
        if ($tp.Text -eq 'Results') {
            if ($global:OpsResultsState) { $global:OpsResultsState.SelectPath = $Path; $global:OpsResultsState.Stale = $true }
            $tabs.SelectedTab = $tp      # the Results tab reloads when it becomes visible
            return
        }
    }
}
