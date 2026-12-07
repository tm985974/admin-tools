# UI_Tab_Overview.psm1   (project-owned)
#
# "Start here": where you are in each technology for the active domain, and
# what to do next. Rebuilt every time the tab is shown.

function New-OverviewTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )
    Set-OpsPageStyle -Page $Page
    $Page.Padding = New-Object System.Windows.Forms.Padding(0)
    $reader = New-OpsReader -App $App
    $Page.Controls.Add((New-OpsPadPanel -Content $reader -Pad 24))
    $st = @{ App = $App; Page = $Page; Reader = $reader; Stale = $true }
    $st.Reload = { Update-OpsStartPage -State $st }.GetNewClosure()
    Register-OpsView -State $st
    $Page.Add_VisibleChanged({ if ($Page.Visible -and $st.Stale) { $st.Stale = $false; & $st.Reload } }.GetNewClosure())
}

function Update-OpsStartPage {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$State)
    $App = $State.App
    try {
        [void](Get-OpsGlossary -App $App)
        $env = Get-OpsEnvKey -App $App
        $R = New-OpsRtf -Accent (Get-OpsAccent 'GEN')
        $R.H1('Ops Trainer')
        $R.Muted('Your journal for learning and checking AD, SCCM, Citrix and vSphere - one domain at a time. Only you use it; nothing in here changes the systems.')
        $R.Note("Domain you are working in: $env", 3)
        $next = New-Object System.Collections.Generic.List[string]
        if (-not ([string]$App.GetSetting('Domain')).Trim()) { $next.Add('Tell Ops Trainer which domain this is: Settings tab, Domain field, Save. Progress, answers and discovery are kept per domain.') }
        foreach ($code in 'AD', 'CM', 'CTX', 'VC', 'GEN') {
            $tech = Get-OpsTech -Code $code
            $p = Get-OpsAreaProgress -App $App -Code $code -EnvKey $env
            $R.H2($tech.Tab)
            $R.Label('Tasks', "$($p.Done) of $($p.Tasks) done" + $(if ($p.Due) { ", $($p.Due) due again" } else { '' }))
            $R.Label('Questions', "$($p.Answered) of $($p.Questions) answered" + $(if ($p.Discovered) { "  ($($p.Discovered) by discovery)" } else { '' }))
            if ($tech.Platform) {
                $run = Get-OpsLatestRun -App $App -Platform $tech.Platform -EnvKey $env
                if ($run) { $R.Label('Discovery', 'last run ' + $(if ($run.Info) { Format-OpsLocalTime ([string]$run.Info.StartedUtc) } else { $run.Name }) + $(if ($run.Info -and [string]$run.Info.Result -and [string]$run.Info.Result -ne 'Completed') { "  -  $($run.Info.Result)" } else { '' })) }
                else { $R.Label('Discovery', 'not run yet'); $next.Add("Run the $($tech.Tab) discovery ($($tech.Tab) tab, Discovery).") }
            }
            if ($p.Due) { $next.Add("$($p.Due) recurring $($tech.Tab) task(s) are due again (Tasks, show: Due again).") }
        }
        $R.H2('Next steps')
        if ($next.Count) { foreach ($n in ($next | Select-Object -First 8)) { $R.Bullet($n) } } else { $R.P('Nothing urgent - pick a task you have not done yet.') }
        $R.H2('How it works')
        $R.Bullet('One tab per technology, each with the same three pages: Tasks (what to learn and check), Questions (what to find out), Discovery (run the read-only inventory and read the report).')
        $R.Bullet('Underlined words are technical terms - rest the mouse on one to see what it stands for and why it matters. General > Glossary lists them all.')
        $R.Bullet('Everything says where it came from: DISCOVERED (by a discovery run, with date and computer) or ENTERED MANUALLY (by you).')
        $R.Bullet('All your data lives in the OpsTrainerData folder beside the EXE - copy the folder and it comes along. The Data tab makes encrypted packs to merge copies from other domains.')
        $State.Reader.Rtf = $R.Text()
    }
    catch { $App.Log('ERROR', 'Start', $_.Exception.ToString()); $State.Reader.Text = "Could not build this page: $($_.Exception.Message)" }
}
