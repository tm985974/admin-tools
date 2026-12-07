# UI_OpsArea.psm1   (LITE TIER)
#
# One main tab per technology - Active Directory, SCCM, Citrix, vSphere - and
# General. Each has the same sub tabs so you can focus on one area at a time:
#   Tasks      what to learn and check, with your progress
#   Questions  what to find out (answered by discovery where possible)
#   Discovery  its settings, Run discovery, and the readable report
# (General: Tasks, Questions, Glossary.)
#
# Views register in $global:OpsViews; when data changes (a run, an import, another
# domain) Set-OpsViewsStale marks them, and each reloads when it is next shown.

function Register-OpsView {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    if (-not ($global:OpsViews -is [System.Collections.ArrayList])) { $global:OpsViews = New-Object System.Collections.ArrayList }
    [void]$global:OpsViews.Add($State)
}

function Set-OpsViewsStale {
    # Every view reloads: now if it is on screen, else when next shown.
    [CmdletBinding()]
    param()
    foreach ($v in @($global:OpsViews)) {
        if (-not $v) { continue }
        $v.Stale = $true
        try { if ($v.Page -and $v.Page.Visible -and $v.Reload) { $v.Stale = $false; & $v.Reload } } catch { }
    }
}

function New-OpsAreaTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page, [Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Code)
    $tech = Get-OpsTech -Code $Code
    $accent = Get-OpsAccent $Code
    $s = Get-OpsStyle
    Set-OpsPageStyle -Page $Page
    $Page.Padding = New-Object System.Windows.Forms.Padding(0)
    [void](Get-OpsGlossary -App $App)
    if (-not $global:OpsEnvHandlerSet) {
        # another environment (domain) picked: everything reloads
        $global:OpsEnvHandlerSet = $true
        Register-EnvironmentChangedHandler -Handler { param($a) Set-OpsViewsStale }
    }

    $head = New-Object System.Windows.Forms.Panel
    $head.Dock = 'Top'; $head.Height = 62; $head.BackColor = $s.Paper
    $title = New-Object System.Windows.Forms.Label
    $title.Text = $tech.Tab; $title.AutoSize = $true; $title.Location = New-Object System.Drawing.Point(16, 8)
    $title.Font = New-OpsFont -Size 16 -Name 'Segoe UI Semibold'; $title.ForeColor = $accent
    $sub = New-Object System.Windows.Forms.Label
    $sub.AutoSize = $true; $sub.Location = New-Object System.Drawing.Point(18, 38); $sub.ForeColor = $s.Muted
    $head.Controls.AddRange(@($title, $sub))
    $strip = New-Object System.Windows.Forms.Panel
    $strip.Dock = 'Top'; $strip.Height = 3; $strip.BackColor = $accent

    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = 'Fill'; $tabs.Font = New-OpsFont -Size 10.5
    $tabs.Padding = New-Object System.Drawing.Point(16, 5)
    $names = @('Tasks', 'Questions')
    if ($tech.Platform) { $names += 'Discovery' } else { $names += 'Glossary' }
    foreach ($n in $names) {
        $tp = New-Object System.Windows.Forms.TabPage $n
        Set-OpsPageStyle -Page $tp
        $tp.Padding = New-Object System.Windows.Forms.Padding(12, 10, 12, 10)
        $tabs.TabPages.Add($tp)
        try {
            switch ($n) {
                'Tasks'     { New-OpsTasksView -Page $tp -App $App -Code $Code }
                'Questions' { New-OpsQuestionsView -Page $tp -App $App -Code $Code }
                'Discovery' { New-OpsDiscoveryView -Page $tp -App $App -Code $Code }
                'Glossary'  { New-OpsGlossaryView -Page $tp -App $App }
            }
        }
        catch {
            $App.Log('ERROR', 'Tabs', "$($tech.Tab) > ${n}: $($_.Exception.ToString())")
            $err = New-Object System.Windows.Forms.Label
            $err.Text = "This page failed to build: $($_.Exception.Message)`r`nDetails are in Session.log."
            $err.Dock = 'Fill'; $err.ForeColor = $s.Red
            $tp.Controls.Add($err)
        }
    }
    $Page.Controls.Add($tabs)
    $Page.Controls.Add($strip)
    $Page.Controls.Add($head)

    $st = @{ App = $App; Page = $Page; Code = $Code; Sub = $sub; Stale = $true }
    $st.Reload = { Update-OpsAreaHeader -State $st }.GetNewClosure()
    Register-OpsView -State $st
    $Page.Add_VisibleChanged({ if ($Page.Visible -and $st.Stale) { $st.Stale = $false; & $st.Reload } }.GetNewClosure())
}

function Get-OpsAreaProgress {
    # Counts for one technology and domain: tasks done / due, questions answered.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Code, [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    $area = (Get-OpsAreas)[$Code]
    $tasks = @(Get-OpsTaskList -App $App | Where-Object { $_.Area -eq $area })
    $prog = Get-OpsProgress -App $App -EnvKey $EnvKey
    $done = 0; $due = 0
    foreach ($t in $tasks) {
        $p = $prog[$t.ID]
        $stt = $(if ($p -and $p.Status) { [string]$p.Status } else { 'Not started' })
        if ($stt -eq 'Done') { $done++ }
        $d = Get-OpsDueText -Frequency $t.Frequency -Status $stt -LastDone $(if ($p) { [string]$p.LastDone } else { '' })
        if ($d -like 'Overdue*' -or $d -eq 'Due today' -or ($d -eq 'Due' -and $stt -ne 'Not started')) { $due++ }
    }
    $qs = @(Get-OpsQuestions -App $App -Code $Code)
    $ans = Get-OpsAnswers -App $App -EnvKey $EnvKey
    $answered = 0; $disc = 0
    foreach ($q in $qs) { $a = $ans[[string]$q.ID]; if ($a -and ([string]$a.Answer).Trim()) { $answered++; if ([string]$a.Source -eq 'Discovered') { $disc++ } } }
    return [pscustomobject]@{ Tasks = $tasks.Count; Done = $done; Due = $due; Questions = $qs.Count; Answered = $answered; Discovered = $disc }
}

function Update-OpsAreaHeader {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    try {
        $env = Get-OpsEnvKey -App $App
        $p = Get-OpsAreaProgress -App $App -Code $State.Code -EnvKey $env
        $t = "Domain: $env     Tasks: $($p.Done) of $($p.Tasks) done" + $(if ($p.Due) { ", $($p.Due) due again" } else { '' }) +
             "     Questions: $($p.Answered) of $($p.Questions) answered" + $(if ($p.Discovered) { " ($($p.Discovered) by discovery)" } else { '' })
        $tech = Get-OpsTech -Code $State.Code
        if ($tech.Platform) {
            $run = Get-OpsLatestRun -App $App -Platform $tech.Platform -EnvKey $env
            $t += "     Last discovery: " + $(if ($run -and $run.Info) { Format-OpsLocalTime ([string]$run.Info.StartedUtc) } elseif ($run) { $run.Name } else { 'never' })
        }
        $State.Sub.Text = $t
    } catch { $State.Sub.Text = '' }
}

function New-OpsAdTab      { [CmdletBinding()] param([Parameter(Mandatory)] $Page, [Parameter(Mandatory)] $App) New-OpsAreaTab -Page $Page -App $App -Code 'AD' }
function New-OpsSccmTab    { [CmdletBinding()] param([Parameter(Mandatory)] $Page, [Parameter(Mandatory)] $App) New-OpsAreaTab -Page $Page -App $App -Code 'CM' }
function New-OpsCitrixTab  { [CmdletBinding()] param([Parameter(Mandatory)] $Page, [Parameter(Mandatory)] $App) New-OpsAreaTab -Page $Page -App $App -Code 'CTX' }
function New-OpsVsphereTab { [CmdletBinding()] param([Parameter(Mandatory)] $Page, [Parameter(Mandatory)] $App) New-OpsAreaTab -Page $Page -App $App -Code 'VC' }
function New-OpsGeneralTab { [CmdletBinding()] param([Parameter(Mandatory)] $Page, [Parameter(Mandatory)] $App) New-OpsAreaTab -Page $Page -App $App -Code 'GEN' }
