# UI_Tab_Questions.psm1   (LITE TIER)
#
# Questions: what to find out from people ("Info Needed" in the master
# workbook), with your answer for the active domain.

function New-OpsQuestionsTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )
    $st = @{ App = $App; Page = $Page; Rows = @(); Current = $null; Loading = $false; EnvKey = '' }

    $hdr = New-Object System.Windows.Forms.Label
    $hdr.Text = 'Questions to ask'; $hdr.Dock = 'Top'; $hdr.Height = 30
    Set-HeaderStyle -App $App -Label $hdr; $hdr.AutoSize = $false
    $sum = New-Object System.Windows.Forms.Label
    $sum.Dock = 'Top'; $sum.Height = 22; $sum.ForeColor = $App.Theme.Muted
    $st.Summary = $sum

    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = 'Top'; $bar.Height = 62
    $box = New-Object System.Windows.Forms.TextBox
    $box.Location = New-Object System.Drawing.Point(48, 5); $box.Width = 240
    $cbArea = New-Object System.Windows.Forms.ComboBox
    $cbArea.DropDownStyle = 'DropDownList'; $cbArea.Location = New-Object System.Drawing.Point(300, 5); $cbArea.Width = 180
    [void]$cbArea.Items.Add('All areas'); foreach ($a in (Get-OpsAreas).Values) { [void]$cbArea.Items.Add($a) }; $cbArea.SelectedIndex = 0
    $cbAns = New-Object System.Windows.Forms.ComboBox
    $cbAns.DropDownStyle = 'DropDownList'; $cbAns.Location = New-Object System.Drawing.Point(490, 5); $cbAns.Width = 130
    foreach ($x in @('All', 'Not answered', 'Answered')) { [void]$cbAns.Items.Add($x) }; $cbAns.SelectedIndex = 0
    $count = New-OpsLabel -X 632 -Y 8 -Muted -App $App
    $bar.Controls.AddRange(@((New-OpsLabel -Text 'Filter:' -X 0 -Y 8), $box, $cbArea, $cbAns, $count, (New-OpsLabel -Text (Get-FilterHintText) -X 48 -Y 34 -Muted -App $App)))
    $st.Area = $cbArea; $st.Answered = $cbAns; $st.Count = $count

    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.SplitterWidth = 6
    $grid = New-OpsGrid -App $App
    foreach ($c in @('ID', 'Area', 'Question', 'Who to ask', 'Answered')) { [void]$grid.Columns.Add(($c -replace ' ', ''), $c) }
    $grid.Columns['ID'].FillWeight = 45; $grid.Columns['Area'].FillWeight = 80; $grid.Columns['Question'].FillWeight = 330
    $grid.Columns['Whotoask'].FillWeight = 90; $grid.Columns['Answered'].FillWeight = 55
    $split.Panel1.Controls.Add($grid)
    $st.Grid = $grid

    $info = New-OpsTextBox -Multi -ReadOnly -App $App
    $info.Dock = 'Top'; $info.Height = 96
    $lbl = New-OpsLabel -Text 'Your answer (this domain)'
    $lbl.Dock = 'Top'; $lbl.AutoSize = $false; $lbl.Height = 22; $lbl.TextAlign = 'BottomLeft'
    $ans = New-OpsTextBox -Multi
    $ans.Dock = 'Fill'
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = 'Bottom'; $flow.Height = 38
    $btnSave = $App.Theme.MakeButton('Save answer')
    $flow.Controls.Add($btnSave)
    $split.Panel2.Controls.Add($ans)
    $split.Panel2.Controls.Add($flow)
    $split.Panel2.Controls.Add($lbl)
    $split.Panel2.Controls.Add($info)
    $st.Info = $info; $st.Answer = $ans; $st.BtnSave = $btnSave

    $Page.Controls.Add($split)
    $Page.Controls.Add($bar)
    $Page.Controls.Add($sum)
    $Page.Controls.Add($hdr)
    $Page.Add_VisibleChanged({
        if (-not $Page.Visible) { return }
        if (-not $st.SplitSet) { $st.SplitSet = $true; try { $split.SplitterDistance = [Math]::Max(120, $split.Height - 280) } catch { } }
        if ($st.Stale) { Import-OpsQuestionsData -State $st }
    }.GetNewClosure())

    $st.Filter = Register-ListFilter -App $App -TextBox $box -OnFilter { param($Regex, $Text) $st.Regex = $Regex; Update-OpsQuestionsGrid -State $st }.GetNewClosure()
    foreach ($cb in @($cbArea, $cbAns)) { $cb.Add_SelectedIndexChanged({ & $st.Filter.Apply }.GetNewClosure()) }
    $grid.Add_SelectionChanged({ Show-OpsQuestionDetail -State $st }.GetNewClosure())
    $btnSave.Add_Click({ Save-OpsQuestionAnswer -State $st }.GetNewClosure())
    Register-EnvironmentChangedHandler -Handler { param($a) $st.Stale = $true; if ($st.Page.Visible) { Import-OpsQuestionsData -State $st } }.GetNewClosure()
    $global:OpsQuestionsState = $st
    Import-OpsQuestionsData -State $st
}

function Import-OpsQuestionsData {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    $State.Stale = $false
    try {
        $State.EnvKey = Get-OpsEnvKey -App $App
        $answers = Get-OpsAnswers -App $App
        $State.Rows = @(foreach ($q in (Get-OpsQuestions -App $App)) {
            $a = $answers[[string]$q.ID]
            $text = $(if ($a) { [string]$a.Answer } else { '' })
            [pscustomobject]@{
                ID = [string]$q.ID; Area = [string]$q.Area; Question = [string]$q.Question; Why = [string]$q.Why; WhoToAsk = [string]$q.WhoToAsk
                Answer = $text; Answered = $(if ($text.Trim()) { 'Yes' } else { '' }); UpdatedUtc = $(if ($a) { [string]$a.UpdatedUtc } else { '' })
            }
        })
    }
    catch {
        $App.Log('ERROR', 'Questions', "load failed: $($_.Exception.Message)")
        $App.SetStatus("Questions could not be read: $($_.Exception.Message)", 'error')
        $State.Rows = @()
    }
    $n = @($State.Rows | Where-Object { $_.Answered }).Count
    $State.Summary.Text = "Domain: $($State.EnvKey)   -   $n of $($State.Rows.Count) answered. Answers are kept per domain and travel in packs."
    & $State.Filter.Apply
}

function Update-OpsQuestionsGrid {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $rows = @(Select-FilterMatch -Items $State.Rows -Regex $State.Regex -Property 'ID', 'Area', 'Question', 'Why', 'WhoToAsk', 'Answer')
    $area = [string]$State.Area.SelectedItem
    if ($area -and $area -ne 'All areas') { $rows = @($rows | Where-Object { $_.Area -eq $area }) }
    switch ([string]$State.Answered.SelectedItem) {
        'Not answered' { $rows = @($rows | Where-Object { -not $_.Answered }) }
        'Answered'     { $rows = @($rows | Where-Object { $_.Answered }) }
    }
    $keep = $(if ($State.Current) { $State.Current.ID } else { '' })
    $g = $State.Grid
    $State.Loading = $true
    $g.SuspendLayout()
    try {
        $g.Rows.Clear()
        foreach ($r in $rows) { $i = $g.Rows.Add($r.ID, $r.Area, $r.Question, $r.WhoToAsk, $r.Answered); $g.Rows[$i].Tag = $r }
    }
    finally { $g.ResumeLayout(); $State.Loading = $false }
    $State.Count.Text = '{0} of {1}' -f $rows.Count, $State.Rows.Count
    foreach ($gr in $g.Rows) { if ($gr.Tag.ID -eq $keep) { $g.ClearSelection(); $gr.Selected = $true; try { $g.CurrentCell = $gr.Cells[0] } catch { }; break } }
    Show-OpsQuestionDetail -State $State
}

function Show-OpsQuestionDetail {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    if ($State.Loading) { return }
    $r = $null
    if ($State.Grid.SelectedRows.Count -gt 0) { $r = $State.Grid.SelectedRows[0].Tag }
    $State.Current = $r
    $State.Answer.Enabled = [bool]$r; $State.BtnSave.Enabled = [bool]$r
    if (-not $r) { $State.Info.Text = ''; $State.Answer.Text = ''; return }
    $nl = "`r`n"
    $when = $(if ($r.UpdatedUtc) { "$nl${nl}Answer saved $($r.UpdatedUtc) (UTC)." } else { '' })
    $State.Info.Text = "$($r.ID)   $($r.Area)$nl$($r.Question)$nl${nl}Why it matters: $($r.Why)${nl}Who to ask: $($r.WhoToAsk)$when"
    $State.Answer.Text = $r.Answer
}

function Save-OpsQuestionAnswer {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $r = $State.Current; $App = $State.App
    if (-not $r) { return }
    try {
        Save-OpsAnswer -App $App -Id $r.ID -Answer $State.Answer.Text.Trim() -EnvKey $State.EnvKey
        $App.LogAction("Questions: answer $($r.ID) saved ($($State.EnvKey))")
        $App.SetStatus("Saved the answer to $($r.ID) for $($State.EnvKey).", 'ok')
    }
    catch { $App.SetStatus("Not saved: $($_.Exception.Message)", 'error'); return }
    Import-OpsQuestionsData -State $State
}
