# UI_Tab_Results.psm1   (LITE TIER)
#
# Results: browse the discovery output kept in the data folder - every domain,
# platform and run. A CSV opens in a filterable grid; text files (repadmin,
# dcdiag, run.log ...) open as text. Compare shows the rows added or removed
# since the previous run of the same platform, which is what you study:
# "what changed since last month".

function New-OpsResultsTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )
    $st = @{ App = $App; Page = $Page; Stale = $true; Built = $true; SelectPath = ''; Table = $null; File = ''; Run = $null }

    $hdr = New-Object System.Windows.Forms.Label
    $hdr.Text = 'Results'; $hdr.Dock = 'Top'; $hdr.Height = 30
    Set-HeaderStyle -App $App -Label $hdr; $hdr.AutoSize = $false
    $sub = New-Object System.Windows.Forms.Label
    $sub.Dock = 'Top'; $sub.Height = 22; $sub.ForeColor = $App.Theme.Muted
    $sub.Text = 'Discovery output in the data folder: domain > platform > run > files. Base conclusions on what these files show.'

    # ---- left: the tree ----
    $left = New-Object System.Windows.Forms.Panel
    $left.Dock = 'Left'; $left.Width = 320
    $tree = New-Object System.Windows.Forms.TreeView
    $tree.Dock = 'Fill'; $tree.HideSelection = $false; $tree.BorderStyle = 'FixedSingle'
    $treeBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $treeBar.Dock = 'Bottom'; $treeBar.Height = 70
    $btnRefresh = $App.Theme.MakeButton('Refresh')
    $btnDelete = $App.Theme.MakeButton('Delete run')
    $btnOpenFolder = $App.Theme.MakeButton('Open folder')
    $treeBar.Controls.AddRange(@($btnRefresh, $btnDelete, $btnOpenFolder))
    $left.Controls.Add($tree); $left.Controls.Add($treeBar)
    $gap = New-Object System.Windows.Forms.Panel; $gap.Dock = 'Left'; $gap.Width = 10

    # ---- right: file view ----
    $right = New-Object System.Windows.Forms.Panel; $right.Dock = 'Fill'
    $title = New-Object System.Windows.Forms.Label
    $title.Dock = 'Top'; $title.Height = 24; $title.AutoEllipsis = $true
    Set-SectionStyle -App $App -Label $title; $title.AutoSize = $false
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = 'Top'; $bar.Height = 62
    $box = New-Object System.Windows.Forms.TextBox
    $box.Location = New-Object System.Drawing.Point(48, 5); $box.Width = 240
    $count = New-OpsLabel -X 300 -Y 8 -Muted -App $App
    $btnCompare = $App.Theme.MakeButton('Compare with previous run')
    $btnCompare.Location = New-Object System.Drawing.Point(420, 2)
    $btnOpenFile = $App.Theme.MakeButton('Open file')
    $btnOpenFile.Location = New-Object System.Drawing.Point(610, 2)
    $bar.Controls.AddRange(@((New-OpsLabel -Text 'Filter:' -X 0 -Y 8), $box, $count, $btnCompare, $btnOpenFile, (New-OpsLabel -Text (Get-FilterHintText) -X 48 -Y 34 -Muted -App $App)))
    $grid = New-OpsGrid -App $App
    $grid.AutoSizeColumnsMode = 'DisplayedCells'
    $text = New-OpsTextBox -Multi -ReadOnly -App $App
    $text.Dock = 'Fill'; $text.WordWrap = $false; $text.ScrollBars = 'Both'; $text.Visible = $false
    $text.Font = New-Object System.Drawing.Font($App.Theme.MonoFontName, $App.Theme.FontSizePt)
    $right.Controls.Add($grid); $right.Controls.Add($text); $right.Controls.Add($bar); $right.Controls.Add($title)

    $Page.Controls.Add($right)
    $Page.Controls.Add($gap)
    $Page.Controls.Add($left)
    $Page.Controls.Add($sub)
    $Page.Controls.Add($hdr)
    $st.Tree = $tree; $st.Title = $title; $st.Box = $box; $st.Count = $count; $st.Grid = $grid; $st.Text = $text
    $st.BtnDelete = $btnDelete; $st.BtnCompare = $btnCompare; $st.BtnOpenFile = $btnOpenFile

    $st.Filter = Register-ListFilter -App $App -TextBox $box -OnFilter { param($Regex, $Text) $st.Regex = $Regex; Update-OpsResultsView -State $st }.GetNewClosure()
    $tree.Add_AfterSelect({ Open-OpsResultsNode -State $st }.GetNewClosure())
    $btnRefresh.Add_Click({ Update-OpsResultsTree -State $st }.GetNewClosure())
    $btnDelete.Add_Click({ Remove-OpsResultsRun -State $st }.GetNewClosure())
    $btnOpenFolder.Add_Click({ Open-OpsResultsPath -State $st -Folder }.GetNewClosure())
    $btnOpenFile.Add_Click({ Open-OpsResultsPath -State $st }.GetNewClosure())
    $btnCompare.Add_Click({ Compare-OpsResultsFile -State $st }.GetNewClosure())
    $Page.Add_VisibleChanged({ if ($Page.Visible -and $st.Stale) { Update-OpsResultsTree -State $st } }.GetNewClosure())
    $global:OpsResultsState = $st
    Set-OpsResultsButtons -State $st
}

function Get-OpsNodeInfo {
    [CmdletBinding()]
    param($Node)
    if ($Node -and $Node.Tag -is [hashtable]) { return $Node.Tag }
    return @{ Kind = ''; Path = '' }
}

function Set-OpsResultsButtons {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $i = Get-OpsNodeInfo $State.Tree.SelectedNode
    $State.BtnDelete.Enabled = ($i.Kind -eq 'Run')
    $State.BtnOpenFile.Enabled = ($i.Kind -eq 'File')
    $State.BtnCompare.Enabled = ($i.Kind -eq 'File' -and $i.Path -like '*.csv')
}

function Update-OpsResultsTree {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $State.Stale = $false
    $keep = $(if ($State.SelectPath) { $State.SelectPath } else { (Get-OpsNodeInfo $State.Tree.SelectedNode).Path })
    $State.SelectPath = ''
    $tree = $State.Tree
    $root = Get-OpsDiscoveryRoot -App $App
    $active = Get-OpsEnvKey -App $App
    $hit = $null
    $tree.BeginUpdate()
    try {
        $tree.Nodes.Clear()
        $runs = @(Get-OpsRunFolders -App $App)
        foreach ($envName in @($runs | ForEach-Object { $_.Env } | Sort-Object -Unique)) {
            $label = $(if ($envName -eq $active) { "$envName  (active)" } else { $envName })
            $en = $tree.Nodes.Add($label); $en.Tag = @{ Kind = 'Env'; Path = (Join-Path $root $envName) }
            foreach ($plat in @($runs | Where-Object { $_.Env -eq $envName } | ForEach-Object { $_.Platform } | Sort-Object -Unique)) {
                $pn = $en.Nodes.Add($plat); $pn.Tag = @{ Kind = 'Platform'; Path = (Join-Path $en.Tag.Path $plat) }
                foreach ($r in @($runs | Where-Object { $_.Env -eq $envName -and $_.Platform -eq $plat })) {
                    $res = ''
                    try { $j = Read-OpsJson -Path (Join-Path $r.Path 'run.json'); if ($j -and $j.Result) { $res = '  - ' + ([string]$j.Result -replace '^(Imported) from .*', '$1') } } catch { }
                    $rn = $pn.Nodes.Add($r.Name + $res); $rn.Tag = @{ Kind = 'Run'; Path = $r.Path }
                    if ($keep -and $r.Path -eq $keep) { $hit = $rn }
                    Add-OpsResultsFiles -Node $rn -Path $r.Path -Keep $keep -Hit ([ref]$hit)
                }
            }
            if ($envName -eq $active) { $en.Expand(); foreach ($n in $en.Nodes) { $n.Expand() } }
        }
        if ($tree.Nodes.Count -eq 0) { $n = $tree.Nodes.Add('(no discovery runs yet - see the Discovery tab)'); $n.Tag = @{ Kind = ''; Path = '' } }
    }
    finally { $tree.EndUpdate() }
    if ($hit) { $tree.SelectedNode = $hit; $hit.EnsureVisible() } else { Set-OpsResultsButtons -State $State }
}

function Add-OpsResultsFiles {
    [CmdletBinding()]
    param($Node, [string]$Path, [string]$Keep, [ref]$Hit)
    foreach ($d in @(Get-ChildItem -LiteralPath $Path -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $dn = $Node.Nodes.Add($d.Name); $dn.Tag = @{ Kind = 'Dir'; Path = $d.FullName }
        if ($Keep -and $d.FullName -eq $Keep) { $Hit.Value = $dn }
        Add-OpsResultsFiles -Node $dn -Path $d.FullName -Keep $Keep -Hit $Hit
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'run.json' } | Sort-Object Name)) {
        $fn = $Node.Nodes.Add($f.Name); $fn.Tag = @{ Kind = 'File'; Path = $f.FullName }
        if ($Keep -and $f.FullName -eq $Keep) { $Hit.Value = $fn }
    }
}

function Open-OpsResultsNode {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    Set-OpsResultsButtons -State $State
    $i = Get-OpsNodeInfo $State.Tree.SelectedNode
    $State.Table = $null; $State.Grid.DataSource = $null
    if ($i.Kind -eq 'Run') {
        $info = ''
        try {
            $j = Read-OpsJson -Path (Join-Path $i.Path 'run.json')
            if ($j) { $info = ($j | ConvertTo-Json -Depth 5) }
        } catch { }
        $files = @(Get-ChildItem -LiteralPath $i.Path -Recurse -File -ErrorAction SilentlyContinue)
        $State.Title.Text = "Run $(Split-Path $i.Path -Leaf) - $($files.Count) file(s)"
        Show-OpsResultsText -State $State -Text ("Folder: $($i.Path)`r`n`r`n$info`r`n`r`nPick a CSV on the left to see its rows.")
        return
    }
    if ($i.Kind -ne 'File') { $State.Title.Text = ''; Show-OpsResultsText -State $State -Text ''; return }
    $State.File = $i.Path
    $State.Title.Text = $i.Path.Substring((Get-OpsDiscoveryRoot -App $State.App).Length).TrimStart('\')
    $ext = [System.IO.Path]::GetExtension($i.Path).ToLowerInvariant()
    try {
        if ($ext -eq '.csv') {
            $rows = @(Import-Csv -LiteralPath $i.Path)
            Show-OpsResultsTable -State $State -Rows $rows
        }
        elseif ($ext -in '.txt', '.log', '.json', '.xml') {
            $len = (Get-Item -LiteralPath $i.Path).Length
            if ($len -gt 4MB) { Show-OpsResultsText -State $State -Text "The file is $([math]::Round($len / 1MB, 1)) MB - use Open file."; return }
            Show-OpsResultsText -State $State -Text ([System.IO.File]::ReadAllText($i.Path))
        }
        else { Show-OpsResultsText -State $State -Text "$([System.IO.Path]::GetFileName($i.Path)) - use Open file (e.g. the GPO report opens in the browser)." }
    }
    catch { Show-OpsResultsText -State $State -Text "Could not read the file: $($_.Exception.Message)" }
}

function Show-OpsResultsText {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State, [AllowEmptyString()] [string]$Text)
    $State.Table = $null
    $State.Grid.Visible = $false; $State.Text.Visible = $true
    $State.Text.Text = ($Text -replace "(?<!`r)`n", "`r`n")
    $State.Count.Text = ''
}

function Show-OpsResultsTable {
    # Rows = objects (Import-Csv). The full set becomes a DataTable; the filter shows a copy.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State, [AllowEmptyCollection()] [object[]]$Rows)
    $dt = New-Object System.Data.DataTable
    $cols = @()
    if ($Rows.Count) { $cols = @($Rows[0].PSObject.Properties | ForEach-Object { $_.Name }) }
    foreach ($c in $cols) { [void]$dt.Columns.Add($c) }
    $dt.BeginLoadData()
    foreach ($r in $Rows) {
        $vals = New-Object object[] $cols.Count
        for ($k = 0; $k -lt $cols.Count; $k++) { $vals[$k] = [string]$r.($cols[$k]) }
        [void]$dt.Rows.Add($vals)
    }
    $dt.EndLoadData()
    $State.Table = $dt
    $State.Columns = $cols
    $State.Text.Visible = $false; $State.Grid.Visible = $true
    & $State.Filter.Apply
}

function Update-OpsResultsView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $dt = $State.Table
    if (-not $dt) { return }
    if ($null -eq $State.Regex) { $view = $dt }
    else {
        $view = $dt.Clone()
        foreach ($r in @(Select-FilterMatch -Items $dt.Rows -Regex $State.Regex -Property $State.Columns)) { $view.ImportRow($r) }
    }
    $State.Grid.DataSource = $null
    $State.Grid.DataSource = $view
    $State.Count.Text = '{0} of {1} row(s)' -f $view.Rows.Count, $dt.Rows.Count
}

function Get-OpsPreviousRunFile {
    # The same file in the previous run of this domain + platform: @{ Path; Run } or $null
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$File)
    $root = Get-OpsDiscoveryRoot -App $App
    $rel = $File.Substring($root.Length).TrimStart('\')
    $seg = $rel.Split('\')
    if ($seg.Count -lt 4) { return $null }
    $inRun = ($seg[3..($seg.Count - 1)] -join '\')
    $runs = @(Get-OpsRunFolders -App $App -EnvKey $seg[0] -Platform $seg[1])
    $after = $false
    foreach ($r in $runs) {      # newest first
        if ($r.Name -eq $seg[2]) { $after = $true; continue }
        if (-not $after) { continue }
        $p = Join-Path $r.Path $inRun
        if (Test-Path -LiteralPath $p) { return @{ Path = $p; Run = $r.Name } }
    }
    return $null
}

function Compare-OpsResultsFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $file = $State.File
    if (-not $file -or $file -notlike '*.csv') { return }
    $prev = Get-OpsPreviousRunFile -App $App -File $file
    if (-not $prev) { $App.SetStatus('No earlier run of this platform has this file - nothing to compare with.', 'warn'); return }
    $new = @(Get-Content -LiteralPath $file -Encoding UTF8)
    $old = @(Get-Content -LiteralPath $prev.Path -Encoding UTF8)
    if (-not $new.Count) { return }
    $oldSet = New-Object 'System.Collections.Generic.HashSet[string]'
    $newSet = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($l in ($old | Select-Object -Skip 1)) { [void]$oldSet.Add($l) }
    foreach ($l in ($new | Select-Object -Skip 1)) { [void]$newSet.Add($l) }
    $added = @($new | Select-Object -Skip 1 | Where-Object { -not $oldSet.Contains($_) })
    $removed = @($old | Select-Object -Skip 1 | Where-Object { -not $newSet.Contains($_) })
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($pair in @(@('Added', $new[0], $added), @('Removed', $(if ($old.Count) { $old[0] } else { $new[0] }), $removed))) {
        if (-not @($pair[2]).Count) { continue }
        foreach ($o in @(ConvertFrom-Csv -InputObject (@($pair[1]) + @($pair[2])))) {
            $x = [ordered]@{ Change = $pair[0] }
            foreach ($p in $o.PSObject.Properties) { $x[$p.Name] = $p.Value }
            $rows.Add([pscustomobject]$x)
        }
    }
    $State.Title.Text = "Compare: $(Split-Path $file -Leaf) - this run vs $($prev.Run): $($added.Count) added, $($removed.Count) removed"
    if ($rows.Count -eq 0) { Show-OpsResultsText -State $State -Text "No rows added or removed since run $($prev.Run) (same rows, maybe in a different order)."; return }
    Show-OpsResultsTable -State $State -Rows $rows.ToArray()
    $App.SetStatus("Changed rows since $($prev.Run): $($added.Count) added, $($removed.Count) removed. Pick the file again for all rows.", 'info')
}

function Open-OpsResultsPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State, [switch]$Folder)
    $i = Get-OpsNodeInfo $State.Tree.SelectedNode
    $path = $i.Path
    if ($Folder) {
        if ($i.Kind -eq 'File') { $path = Split-Path -Parent $i.Path }
        if (-not $path) { $path = Get-OpsDiscoveryRoot -App $State.App }
        if (-not (Test-Path -LiteralPath $path)) { [void](New-Item -ItemType Directory -Path $path -Force) }
    }
    elseif ($i.Kind -ne 'File') { return }
    [void](Invoke-AppCommand -App $State.App -Title $(if ($Folder) { 'Open folder' } else { 'Open file' }) -Code ("Invoke-Item -LiteralPath " + (Format-AppCommandValue $path)) -Kind Read)
}

function Remove-OpsResultsRun {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $i = Get-OpsNodeInfo $State.Tree.SelectedNode
    if ($i.Kind -ne 'Run') { return }
    $n = @(Get-ChildItem -LiteralPath $i.Path -Recurse -File -ErrorAction SilentlyContinue).Count
    $res = Invoke-AppCommand -App $App -Title 'Delete run' -Code ("Remove-Item -LiteralPath " + (Format-AppCommandValue $i.Path) + " -Recurse -Force") `
        -Summary "Deletes this discovery run ($n file(s)) from the data folder on this computer. Copies in packs or other computers are not touched." -RunLabel 'Delete' -Kind Change -Always
    if (-not $res.Ran) { return }
    if (@($res.Errors).Count) { $App.SetStatus("Not deleted: $(@($res.Errors)[0])", 'error') }
    else { $App.LogAction("Results: deleted run $($i.Path)"); $App.SetStatus('Run deleted.', 'ok') }
    Update-OpsResultsTree -State $State
}
