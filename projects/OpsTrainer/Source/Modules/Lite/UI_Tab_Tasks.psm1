# UI_Tab_Tasks.psm1   (LITE TIER)
#
# Tasks: the master list (IT_Ops_Discovery_Master.xlsx, "Master") with your
# progress for the active domain: Status, Last done, Notes, and when a recurring
# task is due again. You can add your own tasks and edit shipped ones (kept in
# Training\MyTasks.json; the shipped text comes back with Delete task).

function New-OpsTasksTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )
    $st = @{ App = $App; Page = $Page; Rows = @(); Shown = @(); Current = $null; Filter = $null; Loading = $false; EnvKey = '' }

    $hdr = New-Object System.Windows.Forms.Label
    $hdr.Text = 'Tasks'; $hdr.Dock = 'Top'; $hdr.Height = 30
    Set-HeaderStyle -App $App -Label $hdr; $hdr.AutoSize = $false

    $sum = New-Object System.Windows.Forms.Label
    $sum.Dock = 'Top'; $sum.Height = 22; $sum.ForeColor = $App.Theme.Muted
    $st.Summary = $sum

    # ---- filter bar ----
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = 'Top'; $bar.Height = 62
    $box = New-Object System.Windows.Forms.TextBox
    $box.Location = New-Object System.Drawing.Point(48, 5); $box.Width = 220
    $cbArea = New-Object System.Windows.Forms.ComboBox
    $cbArea.DropDownStyle = 'DropDownList'; $cbArea.Location = New-Object System.Drawing.Point(280, 5); $cbArea.Width = 180
    [void]$cbArea.Items.Add('All areas'); foreach ($a in (Get-OpsAreas).Values) { [void]$cbArea.Items.Add($a) }; $cbArea.SelectedIndex = 0
    $cbFreq = New-Object System.Windows.Forms.ComboBox
    $cbFreq.DropDownStyle = 'DropDownList'; $cbFreq.Location = New-Object System.Drawing.Point(470, 5); $cbFreq.Width = 130
    [void]$cbFreq.Items.Add('All frequencies'); foreach ($f in (Get-OpsFrequencies)) { [void]$cbFreq.Items.Add($f) }; $cbFreq.SelectedIndex = 0
    $cbStatus = New-Object System.Windows.Forms.ComboBox
    $cbStatus.DropDownStyle = 'DropDownList'; $cbStatus.Location = New-Object System.Drawing.Point(610, 5); $cbStatus.Width = 150
    foreach ($s in @('All statuses', 'Not done yet', 'Due or overdue') + (Get-OpsStatuses)) { [void]$cbStatus.Items.Add($s) }; $cbStatus.SelectedIndex = 0
    $count = New-OpsLabel -X 770 -Y 8 -Muted -App $App
    $hint = New-OpsLabel -Text (Get-FilterHintText) -X 48 -Y 34 -Muted -App $App
    $bar.Controls.AddRange(@((New-OpsLabel -Text 'Filter:' -X 0 -Y 8), $box, $cbArea, $cbFreq, $cbStatus, $count, $hint))
    $st.Box = $box; $st.Area = $cbArea; $st.Freq = $cbFreq; $st.Status = $cbStatus; $st.Count = $count

    # ---- grid (top) and details (bottom) ----
    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.SplitterWidth = 6
    $grid = New-OpsGrid -App $App
    foreach ($c in @('ID', 'Area', 'Frequency', 'Task', 'Status', 'Last done', 'Due')) { [void]$grid.Columns.Add(($c -replace ' ', ''), $c) }
    $grid.Columns['ID'].FillWeight = 40; $grid.Columns['Area'].FillWeight = 80; $grid.Columns['Frequency'].FillWeight = 55
    $grid.Columns['Task'].FillWeight = 330; $grid.Columns['Status'].FillWeight = 55; $grid.Columns['LastDone'].FillWeight = 55; $grid.Columns['Due'].FillWeight = 60
    $split.Panel1.Controls.Add($grid)
    $st.Grid = $grid

    $detail = New-OpsTextBox -Multi -ReadOnly -App $App
    $detail.Dock = 'Fill'
    $right = New-Object System.Windows.Forms.Panel
    $right.Dock = 'Right'; $right.Width = 380; $right.Padding = New-Object System.Windows.Forms.Padding(10, 0, 0, 0)
    $cbSet = New-Object System.Windows.Forms.ComboBox
    $cbSet.DropDownStyle = 'DropDownList'; $cbSet.Location = New-Object System.Drawing.Point(74, 4); $cbSet.Width = 140
    foreach ($s in (Get-OpsStatuses)) { [void]$cbSet.Items.Add($s) }
    $dt = New-Object System.Windows.Forms.DateTimePicker
    $dt.Format = 'Short'; $dt.ShowCheckBox = $true; $dt.Checked = $false; $dt.Location = New-Object System.Drawing.Point(74, 34); $dt.Width = 140
    $top = New-Object System.Windows.Forms.Panel
    $top.Dock = 'Top'; $top.Height = 86
    $top.Controls.AddRange(@((New-OpsLabel -Text 'Status' -X 0 -Y 8), $cbSet, (New-OpsLabel -Text 'Last done' -X 0 -Y 38), $dt,
                              (New-OpsLabel -Text 'Notes (this domain)' -X 0 -Y 66)))
    $notes = New-OpsTextBox -Multi
    $notes.Dock = 'Fill'
    $btnSave = $App.Theme.MakeButton('Save progress')
    $btnToday = $App.Theme.MakeButton('Done today')
    $btnNew = $App.Theme.MakeButton('New task...')
    $btnEdit = $App.Theme.MakeButton('Edit task...')
    $btnDel = $App.Theme.MakeButton('Delete task')
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = 'Bottom'; $flow.Height = 72; $flow.WrapContents = $true; $flow.Padding = New-Object System.Windows.Forms.Padding(0, 4, 0, 0)
    $flow.Controls.AddRange(@($btnSave, $btnToday, $btnNew, $btnEdit, $btnDel))
    $flow.SetFlowBreak($btnToday, $true)
    $right.Controls.Add($notes)
    $right.Controls.Add($flow)
    $right.Controls.Add($top)
    $split.Panel2.Controls.Add($detail)
    $split.Panel2.Controls.Add($right)
    $st.Detail = $detail; $st.SetStatus = $cbSet; $st.Date = $dt; $st.Notes = $notes
    $st.BtnSave = $btnSave; $st.BtnToday = $btnToday; $st.BtnEdit = $btnEdit; $st.BtnDel = $btnDel

    $Page.Controls.Add($split)
    $Page.Controls.Add($bar)
    $Page.Controls.Add($sum)
    $Page.Controls.Add($hdr)
    $setSplit = { try { $split.SplitterDistance = [Math]::Max(120, $split.Height - 290) } catch { } }.GetNewClosure()
    $Page.Add_VisibleChanged({ if ($Page.Visible -and -not $st.SplitSet) { $st.SplitSet = $true; & $setSplit } }.GetNewClosure())

    # ---- wiring ----
    $st.Filter = Register-ListFilter -App $App -TextBox $box -OnFilter { param($Regex, $Text) $st.Regex = $Regex; Update-OpsTasksGrid -State $st }.GetNewClosure()
    foreach ($cb in @($cbArea, $cbFreq, $cbStatus)) { $cb.Add_SelectedIndexChanged({ & $st.Filter.Apply }.GetNewClosure()) }
    $grid.Add_SelectionChanged({ Show-OpsTaskDetail -State $st }.GetNewClosure())
    $btnSave.Add_Click({ Save-OpsTaskProgress -State $st }.GetNewClosure())
    $btnToday.Add_Click({
        if (-not $st.Current) { return }
        $st.SetStatus.SelectedItem = 'Done'; $st.Date.Value = (Get-Date).Date; $st.Date.Checked = $true
        Save-OpsTaskProgress -State $st
    }.GetNewClosure())
    $btnNew.Add_Click({ Edit-OpsTask -State $st -New }.GetNewClosure())
    $btnEdit.Add_Click({ Edit-OpsTask -State $st }.GetNewClosure())
    $grid.Add_CellDoubleClick({ param($s, $e) if ($e.RowIndex -ge 0) { $st.Notes.Focus() } }.GetNewClosure())
    $btnDel.Add_Click({ Remove-OpsTaskRow -State $st }.GetNewClosure())

    # reload when shown (another tab or an import may have changed the data) and on environment change
    $Page.Add_VisibleChanged({ if ($Page.Visible -and $st.Stale) { Import-OpsTasksData -State $st } }.GetNewClosure())
    Register-EnvironmentChangedHandler -Handler { param($a) $st.Stale = $true; if ($st.Page.Visible) { Import-OpsTasksData -State $st } }.GetNewClosure()
    $global:OpsTasksState = $st
    Import-OpsTasksData -State $st
}

function Import-OpsTasksData {
    # (Re)reads tasks and this domain's progress, then refills the grid.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $State.Stale = $false
    try {
        $State.EnvKey = Get-OpsEnvKey -App $App
        $tasks = @(Get-OpsTaskList -App $App)
        $prog = Get-OpsProgress -App $App
        $State.Rows = @(foreach ($t in $tasks) {
            $p = $prog[$t.ID]
            $status = $(if ($p -and $p.Status) { [string]$p.Status } else { 'Not started' })
            $last = $(if ($p) { [string]$p.LastDone } else { '' })
            [pscustomobject]@{
                ID = $t.ID; Area = $t.Area; Frequency = $t.Frequency; Task = $t.Task; Why = $t.Why; How = $t.How; Comments = $t.Comments
                Source = $t.Source; Status = $status; LastDone = $last; Notes = $(if ($p) { [string]$p.Notes } else { '' })
                Due = (Get-OpsDueText -Frequency $t.Frequency -Status $status -LastDone $last)
            }
        })
    }
    catch {
        $App.Log('ERROR', 'Tasks', "load failed: $($_.Exception.Message)")
        $App.SetStatus("Tasks could not be read: $($_.Exception.Message)", 'error')
        $State.Rows = @()
    }
    $done = @($State.Rows | Where-Object { $_.Status -eq 'Done' }).Count
    $learning = @($State.Rows | Where-Object { $_.Status -eq 'Learning' }).Count
    $over = @($State.Rows | Where-Object { $_.Due -like 'Overdue*' -or $_.Due -eq 'Due' -or $_.Due -eq 'Due today' }).Count
    $State.Summary.Text = "Domain: $($State.EnvKey)   -   $done of $($State.Rows.Count) done, $learning learning, $over recurring task(s) due.   Progress is kept per domain (Environment > Domain)."
    & $State.Filter.Apply
}

function Update-OpsTasksGrid {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $area = [string]$State.Area.SelectedItem; $freq = [string]$State.Freq.SelectedItem; $stat = [string]$State.Status.SelectedItem
    $rows = @(Select-FilterMatch -Items $State.Rows -Regex $State.Regex -Property 'ID', 'Area', 'Task', 'Why', 'How', 'Comments', 'Notes')
    if ($area -and $area -ne 'All areas') { $rows = @($rows | Where-Object { $_.Area -eq $area }) }
    if ($freq -and $freq -ne 'All frequencies') { $rows = @($rows | Where-Object { $_.Frequency -eq $freq }) }
    switch ($stat) {
        'All statuses'   { }
        'Not done yet'   { $rows = @($rows | Where-Object { $_.Status -ne 'Done' -and $_.Status -ne 'N/A' }) }
        'Due or overdue' { $rows = @($rows | Where-Object { $_.Due -like 'Overdue*' -or $_.Due -eq 'Due' -or $_.Due -eq 'Due today' }) }
        default          { $rows = @($rows | Where-Object { $_.Status -eq $stat }) }
    }
    $keep = $(if ($State.Current) { $State.Current.ID } else { '' })
    $g = $State.Grid
    $State.Loading = $true
    $g.SuspendLayout()
    try {
        $g.Rows.Clear()
        foreach ($r in $rows) {
            $i = $g.Rows.Add($r.ID, $r.Area, $r.Frequency, $r.Task, $r.Status, $r.LastDone, $r.Due)
            $g.Rows[$i].Tag = $r
            if ($r.Due -like 'Overdue*') { $g.Rows[$i].Cells['Due'].Style.ForeColor = [System.Drawing.Color]::Firebrick }
            if ($r.Status -eq 'Done') { $g.Rows[$i].Cells['Status'].Style.ForeColor = [System.Drawing.Color]::SeaGreen }
        }
    }
    finally { $g.ResumeLayout(); $State.Loading = $false }
    $State.Shown = $rows
    $State.Count.Text = '{0} of {1}' -f $rows.Count, $State.Rows.Count
    $sel = $null
    foreach ($gr in $g.Rows) { if ($gr.Tag.ID -eq $keep) { $sel = $gr; break } }
    if ($sel) { $g.ClearSelection(); $sel.Selected = $true; try { $g.CurrentCell = $sel.Cells[0] } catch { } }
    Show-OpsTaskDetail -State $State
}

function Show-OpsTaskDetail {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    if ($State.Loading) { return }
    $r = $null
    if ($State.Grid.SelectedRows.Count -gt 0) { $r = $State.Grid.SelectedRows[0].Tag }
    $State.Current = $r
    $on = [bool]$r
    foreach ($c in @($State.SetStatus, $State.Date, $State.Notes, $State.BtnSave, $State.BtnToday, $State.BtnEdit)) { $c.Enabled = $on }
    $State.BtnDel.Enabled = ($on -and $r.Source -ne 'Shipped')
    if (-not $r) { $State.Detail.Text = ''; $State.Notes.Text = ''; return }
    $nl = "`r`n"
    $src = switch ($r.Source) { 'Edited' { '  (shipped task, your edit)' } 'Mine' { '  (your task)' } default { '' } }
    $State.Detail.Text = "$($r.ID)   $($r.Area)   $($r.Frequency)$src$nl$nl$($r.Task)$nl$nl" +
                         "WHY IT'S IMPORTANT$nl$($r.Why)$nl$nl" +
                         "HOW TO RUN / FIND OUT$nl$($r.How)$nl$nl" +
                         "COMMENTS$nl$($r.Comments)"
    $State.SetStatus.SelectedItem = $(if ($r.Status) { $r.Status } else { 'Not started' })
    $d = [datetime]::MinValue
    if ($r.LastDone -and [datetime]::TryParse($r.LastDone, [ref]$d)) { $State.Date.Value = $d; $State.Date.Checked = $true }
    else { $State.Date.Value = (Get-Date).Date; $State.Date.Checked = $false }
    $State.Notes.Text = $r.Notes
}

function Save-OpsTaskProgress {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $r = $State.Current; $App = $State.App
    if (-not $r) { return }
    $last = $(if ($State.Date.Checked) { $State.Date.Value.ToString('yyyy-MM-dd') } else { '' })
    try {
        Save-OpsProgressItem -App $App -Id $r.ID -Status ([string]$State.SetStatus.SelectedItem) -LastDone $last -Notes $State.Notes.Text -EnvKey $State.EnvKey
        $App.LogAction("Tasks: progress $($r.ID) = $($State.SetStatus.SelectedItem) $last ($($State.EnvKey))")
        $App.SetStatus("Saved $($r.ID) for $($State.EnvKey).", 'ok')
    }
    catch { $App.SetStatus("Not saved: $($_.Exception.Message)", 'error'); return }
    Import-OpsTasksData -State $State
}

function Remove-OpsTaskRow {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $r = $State.Current; $App = $State.App
    if (-not $r -or $r.Source -eq 'Shipped') { return }
    $what = $(if ($r.Source -eq 'Edited') { "Drop your edit of $($r.ID) and show the shipped text again." } else { "Delete your task $($r.ID). Its progress notes stay in the progress file." })
    $code = "Remove-OpsMyTask -App `$App -Id " + (Format-AppCommandValue $r.ID) + "   # Training\MyTasks.json in the data folder"
    if (-not (Confirm-AppCommand -App $App -Title 'Delete task' -Code $code -Summary $what -RunLabel 'Delete' -Kind Change -Always)) { return }
    try { Remove-OpsMyTask -App $App -Id $r.ID; $App.SetStatus("$($r.ID) removed.", 'ok') }
    catch { $App.SetStatus("Not removed: $($_.Exception.Message)", 'error') }
    $State.Current = $null
    Import-OpsTasksData -State $State
}

function Edit-OpsTask {
    # The task editor: Area, Frequency, Task, Why, How, Comments. New tasks get the next ID of the area.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State, [switch]$New)
    $App = $State.App
    $r = $State.Current
    if (-not $New -and -not $r) { return }
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $(if ($New) { 'New task' } else { "Edit task $($r.ID)" })
    $f.StartPosition = 'CenterParent'; $f.ClientSize = New-Object System.Drawing.Size(620, 520); $f.MinimizeBox = $false
    $f.MinimumSize = New-Object System.Drawing.Size(520, 480); $f.BackColor = $App.Theme.Surface
    $cbA = New-Object System.Windows.Forms.ComboBox; $cbA.DropDownStyle = 'DropDownList'; $cbA.Location = New-Object System.Drawing.Point(110, 12); $cbA.Width = 200
    foreach ($a in (Get-OpsAreas).Values) { [void]$cbA.Items.Add($a) }
    $cbF = New-Object System.Windows.Forms.ComboBox; $cbF.DropDownStyle = 'DropDownList'; $cbF.Location = New-Object System.Drawing.Point(410, 12); $cbF.Width = 196
    foreach ($x in (Get-OpsFrequencies)) { [void]$cbF.Items.Add($x) }
    $f.Controls.AddRange(@((New-OpsLabel -Text 'Area' -X 12 -Y 15), $cbA, (New-OpsLabel -Text 'Frequency' -X 330 -Y 15), $cbF))
    $boxes = @{}
    $y = 46
    foreach ($k in @(@('Task', 'Task / item', 60), @('Why', "Why it's important", 70), @('How', 'How to run / find out', 90), @('Comments', 'Comments', 70))) {
        $f.Controls.Add((New-OpsLabel -Text $k[1] -X 12 -Y ($y + 3)))
        $t = New-OpsTextBox -Multi
        $t.Location = New-Object System.Drawing.Point(110, $y); $t.Size = New-Object System.Drawing.Size(496, $k[2]); $t.Anchor = 'Top, Left, Right'
        $f.Controls.Add($t); $boxes[$k[0]] = $t
        $y += $k[2] + 10
    }
    $ok = $App.Theme.MakeButton('Save task'); $ok.Location = New-Object System.Drawing.Point(410, ($y + 8)); $ok.Anchor = 'Top, Right'
    $cancel = $App.Theme.MakeButton('Cancel'); $cancel.Location = New-Object System.Drawing.Point(516, ($y + 8)); $cancel.Anchor = 'Top, Right'; $cancel.DialogResult = 'Cancel'
    $f.Controls.AddRange(@($ok, $cancel)); $f.CancelButton = $cancel
    if ($New) {
        $cbA.SelectedItem = $(if ($r) { $r.Area } else { (Get-OpsAreas)['GEN'] }); $cbF.SelectedIndex = 0
    } else {
        $cbA.SelectedItem = $r.Area; $cbF.SelectedItem = $r.Frequency
        if ($r.Source -ne 'Mine') { $cbA.Enabled = $false }   # the ID's prefix is the area
        foreach ($k in @('Task', 'Why', 'How', 'Comments')) { $boxes[$k].Text = [string]$r.$k }
    }
    $ok.Add_Click({
        if (-not $boxes['Task'].Text.Trim()) { $boxes['Task'].Focus(); return }
        $f.DialogResult = 'OK'
    }.GetNewClosure())
    try {
        if ($f.ShowDialog() -ne 'OK') { return }
        $area = [string]$cbA.SelectedItem
        $id = $(if ($New) { New-OpsTaskId -App $App -Prefix (Get-OpsAreaPrefix $area) } else { $r.ID })
        $task = [pscustomobject]@{
            ID = $id; Area = $area; Frequency = [string]$cbF.SelectedItem
            Task = $boxes['Task'].Text.Trim(); Why = $boxes['Why'].Text.Trim(); How = $boxes['How'].Text.Trim(); Comments = $boxes['Comments'].Text.Trim()
        }
        Save-OpsMyTask -App $App -Task $task
        $App.LogAction("Tasks: $(if ($New) { 'added' } else { 'edited' }) task $id")
        $App.SetStatus("Saved task $id.", 'ok')
        $State.Current = [pscustomobject]@{ ID = $id }
    }
    catch { $App.SetStatus("Task not saved: $($_.Exception.Message)", 'error') }
    finally { $f.Dispose() }
    Import-OpsTasksData -State $State
}
