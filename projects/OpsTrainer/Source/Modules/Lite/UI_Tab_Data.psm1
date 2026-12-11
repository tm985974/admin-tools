# UI_Tab_Data.psm1   (LITE TIER)
#
# Data: where everything is kept, and packs - one encrypted file to carry your
# progress, answers, own tasks, discovery output and environments to another
# copy of Ops Trainer (another domain, another computer). Import merges: the
# newer item wins, discovery runs already there are left alone.

function New-OpsDataTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )
    $st = @{ App = $App; Page = $Page }
    Set-OpsPageStyle -Page $Page

    $hdr = New-Object System.Windows.Forms.Label
    $hdr.Text = 'Data and packs'; $hdr.Dock = 'Top'; $hdr.Height = 30
    $hdr.Font = New-OpsFont -Size 16 -Name 'Segoe UI Semibold'; $hdr.ForeColor = (Get-OpsAccent 'GEN'); $hdr.AutoSize = $false

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = 'Fill'; $panel.FlowDirection = 'TopDown'; $panel.WrapContents = $false; $panel.AutoScroll = $true

    $sec1 = New-OpsLabel -Text 'Data folder'; $sec1.Font = New-OpsFont -Size 11 -Style Bold; $sec1.ForeColor = (Get-OpsAccent 'GEN'); $sec1.AutoSize = $true; $sec1.Margin = New-Object System.Windows.Forms.Padding(0, 4, 0, 4)
    $info = New-OpsTextBox -Multi -ReadOnly -App $App
    $info.Size = New-Object System.Drawing.Size(760, 150)
    $row1 = New-Object System.Windows.Forms.FlowLayoutPanel; $row1.AutoSize = $true
    $btnOpen = (New-OpsButton 'Open data folder' -App $App)
    $btnRefresh = (New-OpsButton 'Refresh' -App $App)
    $row1.Controls.AddRange(@($btnOpen, $btnRefresh))

    $sec2 = New-OpsLabel -Text 'Export a pack'; $sec2.Font = New-OpsFont -Size 11 -Style Bold; $sec2.ForeColor = (Get-OpsAccent 'GEN'); $sec2.AutoSize = $true; $sec2.Margin = New-Object System.Windows.Forms.Padding(0, 16, 0, 4)
    $note2 = New-OpsLabel -Text 'One encrypted file (AES-256, your passphrase - typed each time, never saved). Discovery output holds account names, IPs and host names: keep packs on the systems they came from.' -Muted -App $App
    $note2.MaximumSize = New-Object System.Drawing.Size(760, 0)
    $scope = New-Object System.Windows.Forms.FlowLayoutPanel; $scope.AutoSize = $true
    $rbOne = New-Object System.Windows.Forms.RadioButton; $rbOne.Text = 'Active domain only'; $rbOne.AutoSize = $true; $rbOne.Checked = $true
    $rbAll = New-Object System.Windows.Forms.RadioButton; $rbAll.Text = 'All domains'; $rbAll.AutoSize = $true
    $scope.Controls.AddRange(@($rbOne, $rbAll))
    $what = New-Object System.Windows.Forms.FlowLayoutPanel; $what.AutoSize = $true
    $chkTraining = New-Object System.Windows.Forms.CheckBox; $chkTraining.Text = 'Progress, answers, notes and your tasks'; $chkTraining.AutoSize = $true; $chkTraining.Checked = $true
    $chkDiscovery = New-Object System.Windows.Forms.CheckBox; $chkDiscovery.Text = 'Discovery output'; $chkDiscovery.AutoSize = $true; $chkDiscovery.Checked = $true
    $chkEnv = New-Object System.Windows.Forms.CheckBox; $chkEnv.Text = 'Environments'; $chkEnv.AutoSize = $true; $chkEnv.Checked = $true
    $what.Controls.AddRange(@($chkTraining, $chkDiscovery, $chkEnv))
    $btnExport = (New-OpsButton 'Export pack...' -App $App)

    $sec3 = New-OpsLabel -Text 'Import a pack'; $sec3.Font = New-OpsFont -Size 11 -Style Bold; $sec3.ForeColor = (Get-OpsAccent 'GEN'); $sec3.AutoSize = $true; $sec3.Margin = New-Object System.Windows.Forms.Padding(0, 16, 0, 4)
    $note3 = New-OpsLabel -Text 'Merges into this copy: for progress, answers and your tasks the newer one wins; discovery runs are added when not here yet (never overwritten); environments are added when missing (needs the admin password or the developer build). You see what will change first.' -Muted -App $App
    $note3.MaximumSize = New-Object System.Drawing.Size(760, 0)
    $btnImport = (New-OpsButton 'Import pack...' -App $App)

    $panel.Controls.AddRange(@($sec1, $info, $row1, $sec2, $note2, $scope, $what, $btnExport, $sec3, $note3, $btnImport))
    $Page.Controls.Add($panel)
    $Page.Controls.Add($hdr)
    $st.Info = $info; $st.One = $rbOne; $st.Training = $chkTraining; $st.Discovery = $chkDiscovery; $st.Env = $chkEnv

    $btnOpen.Add_Click({
        $p = Get-OpsDataRoot -App $st.App
        [void](Invoke-AppCommand -App $st.App -Title 'Open data folder' -Code ("Invoke-Item -LiteralPath " + (Format-AppCommandValue $p)) -Kind Read)
    }.GetNewClosure())
    $btnRefresh.Add_Click({ Update-OpsDataInfo -State $st }.GetNewClosure())
    $btnExport.Add_Click({ Export-OpsPackFromTab -State $st }.GetNewClosure())
    $btnImport.Add_Click({ Import-OpsPackFromTab -State $st }.GetNewClosure())
    $Page.Add_VisibleChanged({ if ($Page.Visible) { Update-OpsDataInfo -State $st } }.GetNewClosure())
}

function Get-OpsFolderSize {
    [CmdletBinding()]
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @{ Files = 0; Bytes = 0 } }
    $f = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)
    $b = 0; foreach ($x in $f) { $b += $x.Length }
    return @{ Files = $f.Count; Bytes = $b }
}

function Format-OpsSize {
    param([double]$Bytes)
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f [math]::Ceiling($Bytes / 1KB))
}

function Update-OpsDataInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $root = Get-OpsDataRoot -App $App
    $nl = "`r`n"
    $where = $(if ($App.PortableData) { 'the Settings folder beside the EXE - copy it with the EXE and everything goes along' } else { 'a temporary folder (the Settings folder beside the EXE could not be written)' })
    $t = "$root$nl($where)$nl$nl"
    foreach ($part in @(@('Training', 'progress, answers, notes, your tasks'), @('Discovery', 'discovery output'), @('Scripts', 'scripts you saved'), @('Packs', 'packs you made'), @('Logs', 'logs'))) {
        $s = Get-OpsFolderSize (Join-Path $root $part[0])
        $t += ('{0,-10} {1,6} file(s) {2,10}   {3}' -f $part[0], $s.Files, (Format-OpsSize $s.Bytes), $part[1]) + $nl
    }
    $domains = @(Get-ChildItem -LiteralPath (Get-OpsPath -App $App 'Training' 'Progress') -Filter *.json -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName })
    $runs = @(Get-OpsRunFolders -App $App)
    $t += "${nl}Domains with progress: $(if ($domains.Count) { $domains -join ', ' } else { '(none yet)' })$nl"
    $t += "Discovery runs: $($runs.Count)   Active domain: $(Get-OpsEnvKey -App $App)"
    $State.Info.Text = $t
}

function Read-OpsPassphrase {
    # Passphrase dialog. -Twice: typed twice (export). Returns the text or $null.
    [CmdletBinding()]
    param([string]$Title = 'Pack passphrase', [string]$Message = '', [switch]$Twice, $App)
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title; $f.FormBorderStyle = 'FixedDialog'; $f.StartPosition = 'CenterParent'
    $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.ClientSize = New-Object System.Drawing.Size(400, $(if ($Twice) { 190 } else { 150 }))
    $msg = New-OpsLabel -Text $Message -X 12 -Y 12
    $msg.MaximumSize = New-Object System.Drawing.Size(376, 0)
    $t1 = New-Object System.Windows.Forms.TextBox; $t1.UseSystemPasswordChar = $true; $t1.Location = New-Object System.Drawing.Point(120, 66); $t1.Width = 266
    $t2 = New-Object System.Windows.Forms.TextBox; $t2.UseSystemPasswordChar = $true; $t2.Location = New-Object System.Drawing.Point(120, 98); $t2.Width = 266; $t2.Visible = [bool]$Twice
    $err = New-OpsLabel -X 12 -Y $(if ($Twice) { 128 } else { 96 }); $err.ForeColor = [System.Drawing.Color]::Firebrick
    $by = $(if ($Twice) { 150 } else { 112 })
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'OK'; $ok.Location = New-Object System.Drawing.Point(216, $by); $ok.Width = 80
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(306, $by); $cancel.Width = 80; $cancel.DialogResult = 'Cancel'
    $f.Controls.AddRange(@($msg, (New-OpsLabel -Text 'Passphrase' -X 12 -Y 69), $t1, $t2, $err, $ok, $cancel))
    if ($Twice) { $f.Controls.Add((New-OpsLabel -Text 'Type it again' -X 12 -Y 101)) }
    $f.AcceptButton = $ok; $f.CancelButton = $cancel
    $ok.Add_Click({
        if ($t1.Text.Length -lt 8) { $err.Text = 'At least 8 characters.'; return }
        if ($Twice -and $t1.Text -cne $t2.Text) { $err.Text = 'The two do not match.'; return }
        $f.DialogResult = 'OK'
    }.GetNewClosure())
    try {
        if ($f.ShowDialog() -ne 'OK') { return $null }
        return $t1.Text
    }
    finally { $t1.Text = ''; $t2.Text = ''; $f.Dispose() }
}

function Export-OpsPackFromTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $include = @()
    if ($State.Training.Checked) { $include += 'Training' }
    if ($State.Discovery.Checked) { $include += 'Discovery' }
    if ($State.Env.Checked) { $include += 'Environments' }
    if (-not $include.Count) { $App.SetStatus('Tick at least one thing to put in the pack.', 'warn'); return }
    $envKey = $(if ($State.One.Checked) { Get-OpsEnvKey -App $App } else { '' })
    $dir = Get-OpsPath -App $App 'Packs'
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Title = 'Export pack'; $dlg.InitialDirectory = $dir; $dlg.Filter = 'Ops Trainer pack (*.opspack)|*.opspack'
    $dlg.FileName = 'OpsTrainer_{0}_{1}.opspack' -f $(if ($envKey) { $envKey } else { 'all' }), (Get-Date).ToString('yyyyMMdd_HHmm')
    try { if ($dlg.ShowDialog() -ne 'OK') { return }; $path = $dlg.FileName } finally { $dlg.Dispose() }
    $pass = Read-OpsPassphrase -Title 'Pack passphrase' -Twice -App $App -Message 'The passphrase locks the pack. You need it to import the pack - it cannot be recovered. At least 8 characters.'
    if (-not $pass) { $App.SetStatus('Export cancelled.', 'warn'); return }
    $code = "Export-OpsPack -App `$App -Path " + (Format-AppCommandValue $path) + " -Include " + (Format-AppCommandValue ([string[]]$include)) +
            $(if ($envKey) { " -EnvKey " + (Format-AppCommandValue $envKey) } else { '' }) +
            " -Passphrase `$passphrase   # typed in the passphrase box - never shown or saved"
    $files = Get-OpsPackFiles -App $App -Include $include -EnvKey $envKey
    $summary = "Writes one encrypted file with $($files.Count) file(s)$(if ($include -contains 'Environments') { ' and the environments' }) - $(if ($envKey) { "domain $envKey" } else { 'all domains' })."
    if (-not (Confirm-AppCommand -App $App -Title 'Export pack' -Code $code -Summary $summary -RunLabel 'Export' -Kind Change -Always)) { $pass = $null; return }
    $frm = $State.Page.FindForm(); if ($frm) { $frm.Cursor = 'WaitCursor' }
    try {
        $m = Export-OpsPack -App $App -Path $path -Passphrase $pass -Include $include -EnvKey $envKey
        $App.LogAction("Data: exported pack $path ($($m.Files) file(s), $($m.Environments) environment(s))")
        $App.SetStatus("Pack written: $path", 'ok')
    }
    catch { $App.Log('ERROR', 'Pack', "export failed: $($_.Exception.Message)"); $App.SetStatus("Export failed: $($_.Exception.Message)", 'error') }
    finally { $pass = $null; if ($frm) { $frm.Cursor = 'Default' } }
}

function Import-OpsPackFromTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Import pack'; $dlg.Filter = 'Ops Trainer pack (*.opspack)|*.opspack|All files (*.*)|*.*'
    $dir = Get-OpsPath -App $App 'Packs'; if (Test-Path -LiteralPath $dir) { $dlg.InitialDirectory = $dir }
    try { if ($dlg.ShowDialog() -ne 'OK') { return }; $path = $dlg.FileName } finally { $dlg.Dispose() }
    $pass = Read-OpsPassphrase -Title 'Pack passphrase' -App $App -Message "The passphrase the pack was made with.`r`n$([System.IO.Path]::GetFileName($path))"
    if (-not $pass) { return }
    $frm = $State.Page.FindForm(); if ($frm) { $frm.Cursor = 'WaitCursor' }
    try { $pack = Read-OpsPack -Path $path -Passphrase $pass; $plan = Get-OpsPackPlan -App $App -Pack $pack }
    catch { $App.SetStatus("Cannot open the pack: $($_.Exception.Message)", 'error'); $pass = $null; return }
    finally { if ($frm) { $frm.Cursor = 'Default' } }
    $summary = Format-OpsPackPlan -Pack $pack -Plan $plan -CanAddEnvironments ([bool]$App.CanEditDefaults)
    $code = "Import-OpsPack -App `$App -Path " + (Format-AppCommandValue $path) + " -Passphrase `$passphrase   # typed in the passphrase box - never shown or saved"
    if (-not (Confirm-AppCommand -App $App -Title 'Import pack' -Code $code -Summary $summary -RunLabel 'Import' -Kind Change -Always)) { $pass = $null; return }
    if ($frm) { $frm.Cursor = 'WaitCursor' }
    try {
        $msg = Import-OpsPack -App $App -Path $path -Passphrase $pass
        $App.LogAction("Data: imported pack $path - $msg")
        $App.SetStatus($msg, 'ok')
    }
    catch { $App.Log('ERROR', 'Pack', "import failed: $($_.Exception.Message)"); $App.SetStatus("Import failed: $($_.Exception.Message)", 'error') }
    finally { $pass = $null; if ($frm) { $frm.Cursor = 'Default' } }
    Set-OpsViewsStale
    Update-OpsDataInfo -State $State
}
