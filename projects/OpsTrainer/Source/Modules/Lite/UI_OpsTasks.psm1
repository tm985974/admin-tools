# UI_OpsTasks.psm1   (LITE TIER)
#
# Tasks sub tab: the master list for ONE technology, with your progress for the
# active domain (Status, Last done, Notes) and when a recurring task is due
# again. The selected task reads like a journal page; technical terms are
# underlined - rest the mouse on one for what it means and why it matters.

function New-OpsTasksView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page, [Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Code)
    $accent = Get-OpsAccent $Code
    $s = Get-OpsStyle
    $st = @{ App = $App; Page = $Page; Code = $Code; Area = (Get-OpsAreas)[$Code]; Rows = @(); Current = $null; Loading = $false; EnvKey = ''; Stale = $true; Accent = $accent }

    # ---- filter bar ----
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Top'; $bar.Height = 40; $bar.WrapContents = $false
    $box = New-Object System.Windows.Forms.TextBox; $box.Width = 220; $box.Margin = New-Object System.Windows.Forms.Padding(0, 6, 10, 0)
    $cbFreq = New-Object System.Windows.Forms.ComboBox; $cbFreq.DropDownStyle = 'DropDownList'; $cbFreq.Width = 150; $cbFreq.Margin = New-Object System.Windows.Forms.Padding(0, 6, 10, 0)
    [void]$cbFreq.Items.Add('Any frequency'); foreach ($f in (Get-OpsFrequencies)) { [void]$cbFreq.Items.Add(($f -replace '^\d-', '')) }; $cbFreq.SelectedIndex = 0
    $cbStatus = New-Object System.Windows.Forms.ComboBox; $cbStatus.DropDownStyle = 'DropDownList'; $cbStatus.Width = 150; $cbStatus.Margin = New-Object System.Windows.Forms.Padding(0, 6, 10, 0)
    foreach ($x in @('Any status', 'Not done yet', 'Due again') + (Get-OpsStatuses)) { [void]$cbStatus.Items.Add($x) }; $cbStatus.SelectedIndex = 0
    $count = New-Object System.Windows.Forms.Label; $count.AutoSize = $true; $count.ForeColor = $s.Muted; $count.Margin = New-Object System.Windows.Forms.Padding(0, 10, 0, 0)
    $find = New-Object System.Windows.Forms.Label; $find.Text = 'Find:'; $find.AutoSize = $true; $find.Margin = New-Object System.Windows.Forms.Padding(0, 10, 4, 0)
    $bar.Controls.AddRange(@($find, $box, $cbFreq, $cbStatus, $count))

    # ---- list (top) and the selected task (bottom) ----
    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.SplitterWidth = 8; $split.BackColor = $s.Paper
    $grid = New-OpsGridView -Accent $accent
    foreach ($c in @(@('ID', 'ID', 45), @('Task', 'Task', 380), @('Freq', 'How often', 70), @('Status', 'Status', 70), @('Last', 'Last done', 70), @('Due', 'Due', 80))) {
        $i = $grid.Columns.Add($c[0], $c[1]); $grid.Columns[$i].FillWeight = $c[2]
    }
    $split.Panel1.Controls.Add($grid)

    $reader = New-OpsReader -App $App
    $right = New-Object System.Windows.Forms.Panel
    $right.Dock = 'Right'; $right.Width = 360; $right.Padding = New-Object System.Windows.Forms.Padding(14, 4, 0, 0); $right.BackColor = $s.Paper
    $top = New-Object System.Windows.Forms.Panel; $top.Dock = 'Top'; $top.Height = 92
    $cbSet = New-Object System.Windows.Forms.ComboBox; $cbSet.DropDownStyle = 'DropDownList'; $cbSet.Location = New-Object System.Drawing.Point(84, 2); $cbSet.Width = 150
    foreach ($x in (Get-OpsStatuses)) { [void]$cbSet.Items.Add($x) }
    $dt = New-Object System.Windows.Forms.DateTimePicker; $dt.Format = 'Short'; $dt.ShowCheckBox = $true; $dt.Checked = $false
    $dt.Location = New-Object System.Drawing.Point(84, 34); $dt.Width = 150
    $l1 = New-Object System.Windows.Forms.Label; $l1.Text = 'Status'; $l1.AutoSize = $true; $l1.Location = New-Object System.Drawing.Point(0, 6)
    $l2 = New-Object System.Windows.Forms.Label; $l2.Text = 'Last done'; $l2.AutoSize = $true; $l2.Location = New-Object System.Drawing.Point(0, 38)
    $l3 = New-Object System.Windows.Forms.Label; $l3.Text = 'My notes (this domain)'; $l3.AutoSize = $true; $l3.Location = New-Object System.Drawing.Point(0, 70); $l3.ForeColor = $s.Muted
    $top.Controls.AddRange(@($l1, $cbSet, $l2, $dt, $l3))
    $notes = New-Object System.Windows.Forms.TextBox
    $notes.Multiline = $true; $notes.ScrollBars = 'Vertical'; $notes.AcceptsReturn = $true; $notes.Dock = 'Fill'; $notes.Font = New-OpsFont
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel; $flow.Dock = 'Bottom'; $flow.Height = 78; $flow.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
    $btnSave = New-OpsButton 'Save progress' -App $App -Accent $accent -Primary
    $btnToday = New-OpsButton 'Done today' -App $App -Accent $accent
    $btnNew = New-OpsButton 'New task...' -App $App -Accent $accent
    $btnEdit = New-OpsButton 'Edit task...' -App $App -Accent $accent
    $btnDel = New-OpsButton 'Delete task' -App $App -Accent $accent
    $flow.Controls.AddRange(@($btnSave, $btnToday, $btnNew, $btnEdit, $btnDel))
    $flow.SetFlowBreak($btnToday, $true)
    $right.Controls.Add($notes); $right.Controls.Add($flow); $right.Controls.Add($top)
    $split.Panel2.Controls.Add((New-OpsPadPanel -Content $reader -Pad 14))
    $split.Panel2.Controls.Add($right)

    $Page.Controls.Add($split)
    $Page.Controls.Add($bar)
    $st.Grid = $grid; $st.Reader = $reader; $st.Box = $box; $st.Freq = $cbFreq; $st.Status = $cbStatus; $st.Count = $count
    $st.SetStatus = $cbSet; $st.Date = $dt; $st.Notes = $notes; $st.BtnSave = $btnSave; $st.BtnToday = $btnToday; $st.BtnEdit = $btnEdit; $st.BtnDel = $btnDel

    $st.Filter = Register-ListFilter -App $App -TextBox $box -OnFilter {
        param($Regex, $Text)
        $st.Regex = $Regex
        try { Update-OpsTasksGrid -State $st }
        catch { $st.App.Log('ERROR', 'Tasks', "$($_.Exception.Message) | $($_.InvocationInfo.PositionMessage) | $($_.ScriptStackTrace)") }
    }.GetNewClosure()
    foreach ($cb in @($cbFreq, $cbStatus)) { $cb.Add_SelectedIndexChanged({ & $st.Filter.Apply }.GetNewClosure()) }
    $grid.Add_SelectionChanged({
        try { Show-OpsTaskDetail -State $st }
        catch { $st.App.Log('ERROR', 'Tasks', "detail: $($_.Exception.Message) | $($_.InvocationInfo.PositionMessage) | $($_.ScriptStackTrace)") }
    }.GetNewClosure())
    $btnSave.Add_Click({ Save-OpsTaskProgress -State $st }.GetNewClosure())
    $btnToday.Add_Click({
        if (-not $st.Current) { return }
        $st.SetStatus.SelectedItem = 'Done'; $st.Date.Value = (Get-Date).Date; $st.Date.Checked = $true
        Save-OpsTaskProgress -State $st
    }.GetNewClosure())
    $btnNew.Add_Click({ Edit-OpsTask -State $st -New }.GetNewClosure())
    $btnEdit.Add_Click({ Edit-OpsTask -State $st }.GetNewClosure())
    $btnDel.Add_Click({ Remove-OpsTaskRow -State $st }.GetNewClosure())

    $st.Reload = { Import-OpsTasksData -State $st }.GetNewClosure()
    Register-OpsView -State $st
    $Page.Add_VisibleChanged({
        if (-not $Page.Visible) { return }
        if (-not $st.SplitSet) { $st.SplitSet = $true; try { $split.SplitterDistance = [Math]::Max(140, [int]($split.Height * 0.45)) } catch { } }
        if ($st.Stale) { $st.Stale = $false; & $st.Reload }
    }.GetNewClosure())
}

function Import-OpsTasksData {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    try {
        $State.EnvKey = Get-OpsEnvKey -App $App
        $prog = Get-OpsProgress -App $App
        $State.Rows = @(foreach ($t in @(Get-OpsTaskList -App $App | Where-Object { $_.Area -eq $State.Area })) {
            $p = $prog[$t.ID]
            $status = $(if ($p -and $p.Status) { [string]$p.Status } else { 'Not started' })
            $last = $(if ($p) { [string]$p.LastDone } else { '' })
            [pscustomobject]@{
                ID = $t.ID; Area = $t.Area; Frequency = $t.Frequency; Freq = ($t.Frequency -replace '^\d-', ''); Task = $t.Task; Why = $t.Why; How = $t.How; Comments = $t.Comments
                Source = $t.Source; Status = $status; LastDone = $last; Notes = $(if ($p) { [string]$p.Notes } else { '' })
                Due = (Get-OpsDueText -Frequency $t.Frequency -Status $status -LastDone $last)
            }
        })
    }
    catch { $App.Log('ERROR', 'Tasks', "load failed: $($_.Exception.Message)"); $App.SetStatus("Tasks could not be read: $($_.Exception.Message)", 'error'); $State.Rows = @() }
    & $State.Filter.Apply
}

function Update-OpsTasksGrid {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $freq = [string]$State.Freq.SelectedItem; $stat = [string]$State.Status.SelectedItem
    $rows = @(Select-FilterMatch -Items $State.Rows -Regex $State.Regex -Property 'ID', 'Task', 'Why', 'How', 'Comments', 'Notes')
    if ($freq -and $freq -ne 'Any frequency') { $rows = @($rows | Where-Object { $_.Freq -eq $freq }) }
    switch ($stat) {
        'Not done yet' { $rows = @($rows | Where-Object { $_.Status -ne 'Done' -and $_.Status -ne 'N/A' }) }
        'Due again'    { $rows = @($rows | Where-Object { $_.Due -like 'Overdue*' -or $_.Due -eq 'Due today' -or ($_.Due -eq 'Due' -and $_.Status -ne 'Not started') }) }
        { (Get-OpsStatuses) -contains $_ } { $rows = @($rows | Where-Object { $_.Status -eq $stat }) }
    }
    $keep = $(if ($State.Current) { $State.Current.ID } else { '' })
    $g = $State.Grid; $s = Get-OpsStyle
    $State.Loading = $true
    $g.SuspendLayout()
    try {
        $g.Rows.Clear()
        foreach ($r in $rows) {
            $i = $g.Rows.Add($r.ID, $r.Task, $r.Freq, $r.Status, $r.LastDone, $r.Due)
            $row = $g.Rows[$i]; $row.Tag = $r
            $tip = Get-OpsGlossaryTipText -Text $r.Task
            if ($tip) { $row.Cells['Task'].ToolTipText = $tip }
            if ($r.Due -like 'Overdue*') { $row.Cells['Due'].Style.ForeColor = $s.Red }
            if ($r.Status -eq 'Done') { $row.Cells['Status'].Style.ForeColor = $s.Green }
            elseif ($r.Status -eq 'Learning') { $row.Cells['Status'].Style.ForeColor = $s.Orange }
        }
    }
    finally { $g.ResumeLayout(); $State.Loading = $false }
    $done = @($State.Rows | Where-Object { $_.Status -eq 'Done' }).Count
    $State.Count.Text = "$($rows.Count) shown   -   $done of $($State.Rows.Count) done"
    foreach ($gr in $g.Rows) { if ($gr.Tag.ID -eq $keep) { $g.ClearSelection(); $gr.Selected = $true; try { $g.CurrentCell = $gr.Cells[0] } catch { }; break } }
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
    if (-not $r) { $State.Reader.Rtf = (New-OpsRtf -Accent $State.Accent).Text(); $State.Notes.Text = ''; return }
    $doc = New-OpsRtf -Accent $State.Accent
    $doc.H2($r.Task)
    $src = switch ($r.Source) { 'Edited' { '  -  shipped task, edited by you' } 'Mine' { '  -  your own task' } default { '' } }
    $doc.Note("$($r.ID)   -   $($r.Freq)$src", 2)
    if ($r.Why) { $doc.H3('Why it matters'); $doc.P($r.Why) }
    if ($r.How) { $doc.H3('How to do it / find out'); $doc.P($r.How) }
    if ($r.Comments) { $doc.H3('Tips from the list'); $doc.P($r.Comments) }
    $State.Reader.Rtf = $doc.Text()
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
    Set-OpsViewsStale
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
    Set-OpsViewsStale
}

function Edit-OpsTask {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State, [switch]$New)
    $App = $State.App; $s = Get-OpsStyle
    $r = $State.Current
    if (-not $New -and -not $r) { return }
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $(if ($New) { 'New task' } else { 'Edit task' })
    $f.StartPosition = 'CenterParent'; $f.ClientSize = New-Object System.Drawing.Size(640, 520); $f.MinimizeBox = $false
    $f.BackColor = $s.Paper; $f.Font = New-OpsFont
    $cbF = New-Object System.Windows.Forms.ComboBox; $cbF.DropDownStyle = 'DropDownList'; $cbF.Location = New-Object System.Drawing.Point(150, 12); $cbF.Width = 200
    foreach ($x in (Get-OpsFrequencies)) { [void]$cbF.Items.Add($x) }
    $lf = New-Object System.Windows.Forms.Label; $lf.Text = 'How often'; $lf.AutoSize = $true; $lf.Location = New-Object System.Drawing.Point(12, 15)
    $f.Controls.AddRange(@($lf, $cbF))
    $boxes = @{}
    $y = 48
    foreach ($k in @(@('Task', 'Task', 60), @('Why', 'Why it matters', 70), @('How', 'How to do it', 90), @('Comments', 'Tips', 70))) {
        $l = New-Object System.Windows.Forms.Label; $l.Text = $k[1]; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point(12, ($y + 3))
        $t = New-Object System.Windows.Forms.TextBox; $t.Multiline = $true; $t.ScrollBars = 'Vertical'; $t.AcceptsReturn = $true
        $t.Location = New-Object System.Drawing.Point(150, $y); $t.Size = New-Object System.Drawing.Size(476, $k[2]); $t.Anchor = 'Top, Left, Right'
        $f.Controls.AddRange(@($l, $t)); $boxes[$k[0]] = $t
        $y += $k[2] + 12
    }
    $ok = New-OpsButton 'Save task' -App $App -Accent $State.Accent -Primary; $ok.Location = New-Object System.Drawing.Point(420, ($y + 8))
    $cancel = New-OpsButton 'Cancel' -App $App -Accent $State.Accent; $cancel.Location = New-Object System.Drawing.Point(530, ($y + 8)); $cancel.DialogResult = 'Cancel'
    $f.Controls.AddRange(@($ok, $cancel)); $f.CancelButton = $cancel
    if ($New) { $cbF.SelectedIndex = 0 }
    else { $cbF.SelectedItem = $r.Frequency; foreach ($k in @('Task', 'Why', 'How', 'Comments')) { $boxes[$k].Text = [string]$r.$k } }
    $ok.Add_Click({ if (-not $boxes['Task'].Text.Trim()) { $boxes['Task'].Focus(); return }; $f.DialogResult = 'OK' }.GetNewClosure())
    try {
        if ($f.ShowDialog() -ne 'OK') { return }
        $id = $(if ($New) { New-OpsTaskId -App $App -Prefix $State.Code } else { $r.ID })
        $task = [pscustomobject]@{ ID = $id; Area = $State.Area; Frequency = [string]$cbF.SelectedItem
            Task = $boxes['Task'].Text.Trim(); Why = $boxes['Why'].Text.Trim(); How = $boxes['How'].Text.Trim(); Comments = $boxes['Comments'].Text.Trim() }
        Save-OpsMyTask -App $App -Task $task
        $App.LogAction("Tasks: $(if ($New) { 'added' } else { 'edited' }) task $id")
        $App.SetStatus("Saved task $id.", 'ok')
        $State.Current = [pscustomobject]@{ ID = $id }
    }
    catch { $App.SetStatus("Task not saved: $($_.Exception.Message)", 'error') }
    finally { $f.Dispose() }
    Set-OpsViewsStale
}
