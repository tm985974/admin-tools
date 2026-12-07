# UI_OpsQuestions.psm1   (LITE TIER)
#
# Questions sub tab: one question per ID for ONE technology, answered per
# domain. Answers are DISCOVERED (filled from the latest discovery run - the
# source is shown) or ENTERED by you. Your own answer always wins; when
# discovery later finds something different it is shown beside yours.
# Compare domains shows every domain's answer side by side.

function New-OpsQuestionsView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page, [Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Code)
    $accent = Get-OpsAccent $Code
    $s = Get-OpsStyle
    $st = @{ App = $App; Page = $Page; Code = $Code; Rows = @(); Current = $null; Loading = $false; EnvKey = ''; Stale = $true; Accent = $accent }

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Top'; $bar.Height = 42; $bar.WrapContents = $false
    $find = New-Object System.Windows.Forms.Label; $find.Text = 'Find:'; $find.AutoSize = $true; $find.Margin = New-Object System.Windows.Forms.Padding(0, 10, 4, 0)
    $box = New-Object System.Windows.Forms.TextBox; $box.Width = 200; $box.Margin = New-Object System.Windows.Forms.Padding(0, 6, 10, 0)
    $cbShow = New-Object System.Windows.Forms.ComboBox; $cbShow.DropDownStyle = 'DropDownList'; $cbShow.Width = 170; $cbShow.Margin = New-Object System.Windows.Forms.Padding(0, 6, 10, 0)
    foreach ($x in @('All questions', 'Not answered yet', 'Answered', 'Answered by discovery', 'Answered by me')) { [void]$cbShow.Items.Add($x) }; $cbShow.SelectedIndex = 0
    $count = New-Object System.Windows.Forms.Label; $count.AutoSize = $true; $count.ForeColor = $s.Muted; $count.Margin = New-Object System.Windows.Forms.Padding(0, 10, 14, 0)
    $btnFill = New-OpsButton 'Fill from discovery' -App $App -Accent $accent
    $btnCompare = New-OpsButton 'Compare domains' -App $App -Accent $accent
    $bar.Controls.AddRange(@($find, $box, $cbShow, $count, $btnFill, $btnCompare))

    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.SplitterWidth = 8; $split.BackColor = $s.Paper
    $grid = New-OpsGridView -Accent $accent
    foreach ($c in @(@('ID', 'ID', 55), @('Question', 'Question', 330), @('Answer', 'Answer', 200), @('Source', 'Source', 90))) {
        $i = $grid.Columns.Add($c[0], $c[1]); $grid.Columns[$i].FillWeight = $c[2]
    }
    $split.Panel1.Controls.Add($grid)

    $reader = New-OpsReader -App $App
    $right = New-Object System.Windows.Forms.Panel
    $right.Dock = 'Right'; $right.Width = 380; $right.Padding = New-Object System.Windows.Forms.Padding(14, 4, 0, 0); $right.BackColor = $s.Paper
    $lbl = New-Object System.Windows.Forms.Label; $lbl.Text = 'My answer (this domain)'; $lbl.Dock = 'Top'; $lbl.Height = 24; $lbl.ForeColor = $s.Muted
    $pick = New-Object System.Windows.Forms.ComboBox; $pick.DropDownStyle = 'DropDown'; $pick.Dock = 'Top'; $pick.Font = New-OpsFont -Size 10.5
    $ansBox = New-Object System.Windows.Forms.TextBox; $ansBox.Multiline = $true; $ansBox.ScrollBars = 'Vertical'; $ansBox.AcceptsReturn = $true; $ansBox.Dock = 'Fill'; $ansBox.Font = New-OpsFont
    $hint = New-Object System.Windows.Forms.Label; $hint.Dock = 'Top'; $hint.Height = 22; $hint.ForeColor = $s.Muted
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel; $flow.Dock = 'Bottom'; $flow.Height = 44; $flow.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
    $btnSave = New-OpsButton 'Save answer' -App $App -Accent $accent -Primary
    $btnUse = New-OpsButton 'Use discovered answer' -App $App -Accent $accent
    $flow.Controls.AddRange(@($btnSave, $btnUse))
    $right.Controls.Add($ansBox); $right.Controls.Add($hint); $right.Controls.Add($pick); $right.Controls.Add($flow); $right.Controls.Add($lbl)
    $split.Panel2.Controls.Add((New-OpsPadPanel -Content $reader -Pad 14))
    $split.Panel2.Controls.Add($right)

    $Page.Controls.Add($split)
    $Page.Controls.Add($bar)
    $st.Grid = $grid; $st.Reader = $reader; $st.Show = $cbShow; $st.Count = $count; $st.Pick = $pick; $st.TextBox = $ansBox; $st.Hint = $hint
    $st.BtnSave = $btnSave; $st.BtnUse = $btnUse

    $st.Filter = Register-ListFilter -App $App -TextBox $box -OnFilter {
        param($Regex, $Text)
        $st.Regex = $Regex
        try { Update-OpsQuestionsGrid -State $st }
        catch { $st.App.Log('ERROR', 'Questions', "$($_.Exception.Message) | $($_.InvocationInfo.PositionMessage) | $($_.ScriptStackTrace)") }
    }.GetNewClosure()
    $cbShow.Add_SelectedIndexChanged({ & $st.Filter.Apply }.GetNewClosure())
    $grid.Add_SelectionChanged({
        try { Show-OpsQuestionDetail -State $st }
        catch { $st.App.Log('ERROR', 'Questions', "detail: $($_.Exception.Message) | $($_.InvocationInfo.PositionMessage) | $($_.ScriptStackTrace)") }
    }.GetNewClosure())
    $btnSave.Add_Click({ Save-OpsQuestionAnswer -State $st }.GetNewClosure())
    $btnUse.Add_Click({ Use-OpsDiscoveredAnswer -State $st }.GetNewClosure())
    $btnFill.Add_Click({
        $n = 0
        try { $n = Update-OpsAutoAnswers -App $st.App } catch { $st.App.SetStatus("Could not fill answers: $($_.Exception.Message)", 'error'); return }
        $st.App.SetStatus($(if ($n) { "$n answer(s) filled or refreshed from discovery." } else { 'Nothing new from discovery (run it first, or the answers are already up to date).' }), 'ok')
        Set-OpsViewsStale
    }.GetNewClosure())
    $btnCompare.Add_Click({ Show-OpsCompareDomains -App $st.App -Code $st.Code }.GetNewClosure())

    $st.Reload = { Import-OpsQuestionsData -State $st }.GetNewClosure()
    Register-OpsView -State $st
    $Page.Add_VisibleChanged({
        if (-not $Page.Visible) { return }
        if (-not $st.SplitSet) { $st.SplitSet = $true; try { $split.SplitterDistance = [Math]::Max(140, [int]($split.Height * 0.45)) } catch { } }
        if ($st.Stale) { $st.Stale = $false; & $st.Reload }
    }.GetNewClosure())
}

function Get-OpsSourceText {
    param([string]$Source, [string]$Answer)
    if (-not $Answer.Trim()) { return '' }
    if ($Source -eq 'Discovered') { return 'Discovered' }
    return 'Entered by me'
}

function Import-OpsQuestionsData {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    try {
        $State.EnvKey = Get-OpsEnvKey -App $App
        $ans = Get-OpsAnswers -App $App
        $State.Rows = @(foreach ($q in (Get-OpsQuestions -App $App -Code $State.Code)) {
            $a = $ans[[string]$q.ID]
            $text = $(if ($a) { [string]$a.Answer } else { '' })
            [pscustomobject]@{
                ID = [string]$q.ID; Question = [string]$q.Question; Why = [string]$q.Why; WhoToAsk = [string]$q.WhoToAsk
                Type = [string]$q.Type; Choices = @($q.Choices); Auto = [string]$q.Auto
                Answer = $text; Source = $(if ($a) { [string]$a.Source } else { '' }); SourceText = (Get-OpsSourceText $(if ($a) { [string]$a.Source } else { '' }) $text)
                Evidence = $(if ($a) { [string]$a.Evidence } else { '' }); Suggested = $(if ($a -and $a.PSObject.Properties['Suggested']) { [string]$a.Suggested } else { '' })
                UpdatedUtc = $(if ($a) { [string]$a.UpdatedUtc } else { '' })
            }
        })
    }
    catch { $App.Log('ERROR', 'Questions', "load failed: $($_.Exception.Message)"); $App.SetStatus("Questions could not be read: $($_.Exception.Message)", 'error'); $State.Rows = @() }
    & $State.Filter.Apply
}

function Update-OpsQuestionsGrid {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $rows = @(Select-FilterMatch -Items $State.Rows -Regex $State.Regex -Property 'ID', 'Question', 'Why', 'WhoToAsk', 'Answer')
    switch ([string]$State.Show.SelectedItem) {
        'Not answered yet'      { $rows = @($rows | Where-Object { -not ([string]$_.Answer).Trim() }) }
        'Answered'              { $rows = @($rows | Where-Object { ([string]$_.Answer).Trim() }) }
        'Answered by discovery' { $rows = @($rows | Where-Object { $_.SourceText -eq 'Discovered' }) }
        'Answered by me'        { $rows = @($rows | Where-Object { $_.SourceText -eq 'Entered by me' }) }
    }
    $keep = $(if ($State.Current) { $State.Current.ID } else { '' })
    $g = $State.Grid; $s = Get-OpsStyle
    $State.Loading = $true
    $g.SuspendLayout()
    try {
        $g.Rows.Clear()
        foreach ($r in $rows) {
            $i = $g.Rows.Add($r.ID, $r.Question, $r.Answer, $r.SourceText)
            $row = $g.Rows[$i]; $row.Tag = $r
            $tip = Get-OpsGlossaryTipText -Text $r.Question
            if ($tip) { $row.Cells['Question'].ToolTipText = $tip }
            if ($r.SourceText -eq 'Discovered') { $row.Cells['Source'].Style.ForeColor = $s.Green }
            elseif ($r.SourceText) { $row.Cells['Source'].Style.ForeColor = $s.Orange }
        }
    }
    finally { $g.ResumeLayout(); $State.Loading = $false }
    $n = @($State.Rows | Where-Object { ([string]$_.Answer).Trim() }).Count
    $State.Count.Text = "$n of $($State.Rows.Count) answered"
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
    foreach ($c in @($State.Pick, $State.TextBox, $State.BtnSave)) { $c.Enabled = [bool]$r }
    $State.BtnUse.Enabled = ($r -and $r.Auto -and ($r.Suggested -or $r.Source -ne 'Discovered'))
    if (-not $r) { $State.Reader.Rtf = (New-OpsRtf -Accent $State.Accent).Text(); $State.TextBox.Text = ''; $State.Pick.Text = ''; return }

    $doc = New-OpsRtf -Accent $State.Accent
    $doc.H2($r.Question)
    $doc.Note("$($r.ID)   -   ask: $($r.WhoToAsk)", 2)
    $doc.H3('Why it matters'); $doc.P($r.Why)
    if (([string]$r.Answer).Trim()) {
        $doc.H3('Current answer')
        $doc.P($r.Answer)
        if ($r.Source -eq 'Discovered') { $doc.Note("DISCOVERED  -  from $($r.Evidence)", 5) }
        else { $doc.Note("ENTERED MANUALLY  -  $(Format-OpsLocalTime $r.UpdatedUtc)" + $(if ($r.Evidence) { "  ($($r.Evidence))" } else { '' }), 6) }
        if ($r.Suggested) { $doc.Muted("Discovery says: $($r.Suggested)") }
    }
    elseif ($r.Auto) { $doc.Muted('Discovery can answer this: run the discovery for this technology, then Fill from discovery.') }
    else { $doc.Muted('Only a person can answer this one - ask, then type the answer on the right.') }
    $State.Reader.Rtf = $doc.Text()

    $choice = @('YesNo', 'Choice') -contains $r.Type
    $State.Pick.Visible = $choice
    $State.Pick.Items.Clear()
    foreach ($c in @($r.Choices)) { if ($c) { [void]$State.Pick.Items.Add([string]$c) } }
    if ($choice) { $State.Pick.Text = $r.Answer; $State.TextBox.Text = ''; $State.Hint.Text = 'Pick one, or type your own. Extra detail can go below.' }
    else { $State.Pick.Text = ''; $State.TextBox.Text = $r.Answer; $State.Hint.Text = $(switch ($r.Type) { 'Date' { 'A date, e.g. 2026-03-01' } 'Number' { 'A number' } default { 'Type the answer.' } }) }
}

function Save-OpsQuestionAnswer {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $r = $State.Current; $App = $State.App
    if (-not $r) { return }
    $ans = $(if ($State.Pick.Visible) {
        $p = $State.Pick.Text.Trim(); $t = $State.TextBox.Text.Trim()
        if ($p -and $t) { "$p - $t" } elseif ($p) { $p } else { $t }
    } else { $State.TextBox.Text.Trim() })
    try {
        Save-OpsAnswer -App $App -Id $r.ID -Answer $ans -Source Manual -Evidence '' -Suggested $r.Suggested -EnvKey $State.EnvKey
        $App.LogAction("Questions: answer $($r.ID) saved ($($State.EnvKey))")
        $App.SetStatus("Saved your answer to $($r.ID) for $($State.EnvKey).", 'ok')
    }
    catch { $App.SetStatus("Not saved: $($_.Exception.Message)", 'error'); return }
    Set-OpsViewsStale
}

function Use-OpsDiscoveredAnswer {
    # Drop your own answer and take what discovery found.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $r = $State.Current; $App = $State.App
    if (-not $r) { return }
    try {
        Save-OpsAnswer -App $App -Id $r.ID -Answer '' -Source Discovered -Evidence '' -EnvKey $State.EnvKey
        $n = Update-OpsAutoAnswers -App $App -EnvKey $State.EnvKey
        $App.SetStatus($(if ($n) { "Using the discovered answer for $($r.ID)." } else { "Discovery has no answer for $($r.ID) yet - run the discovery first." }), 'ok')
    }
    catch { $App.SetStatus("Could not do that: $($_.Exception.Message)", 'error') }
    Set-OpsViewsStale
}

function Show-OpsCompareDomains {
    # Every domain's answer to every question of this technology, side by side.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Code)
    $tech = Get-OpsTech -Code $Code
    $domains = @(Get-OpsAnswerDomains -App $App)
    $doc = New-OpsRtf -Accent (Get-OpsAccent $Code)
    $doc.H1("$($tech.Tab)  -  answers across domains")
    if (-not $domains.Count) { $doc.P('No answers saved yet in any domain.') }
    else {
        $doc.Muted("Domains: $($domains -join ', ').  Questions whose answers differ are marked.")
        $all = @{}; foreach ($d in $domains) { $all[$d] = Get-OpsAnswers -App $App -EnvKey $d }
        foreach ($q in (Get-OpsQuestions -App $App -Code $Code)) {
            $doc.H3("$($q.ID)   $($q.Question)")
            $vals = @()
            foreach ($d in $domains) {
                $a = $all[$d][[string]$q.ID]
                $v = $(if ($a -and ([string]$a.Answer).Trim()) { [string]$a.Answer } else { '' })
                if ($v) { $vals += $v.ToLowerInvariant() }
                $tag = $(if (-not $v) { '' } elseif ([string]$a.Source -eq 'Discovered') { '   (discovered)' } else { '   (entered by me)' })
                $doc.Label($d, $(if ($v) { $v + $tag } else { '-' }))
            }
            if (@($vals | Sort-Object -Unique).Count -gt 1) { $doc.Note('Different across domains', 6) }
        }
    }
    $f = New-Object System.Windows.Forms.Form
    $f.Text = "Compare domains - $($tech.Tab)"; $f.StartPosition = 'CenterParent'; $f.Size = New-Object System.Drawing.Size(900, 700)
    $f.BackColor = (Get-OpsStyle).Paper
    $rd = New-OpsReader -App $App
    $f.Controls.Add((New-OpsPadPanel -Content $rd -Pad 16))
    $rd.Rtf = $doc.Text()
    try { [void]$f.ShowDialog() } finally { $f.Dispose() }
}
