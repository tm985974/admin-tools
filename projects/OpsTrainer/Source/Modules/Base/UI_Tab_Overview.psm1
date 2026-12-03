# UI_Tab_Overview.psm1   (BASE TIER)
#
# The Overview tab: what Ops Trainer is for, how its data travels, and the
# rules the discovery scripts follow.

function New-OverviewTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )

    $header = New-Object System.Windows.Forms.Label
    $header.Text = 'Ops Trainer'; $header.Dock = 'Top'; $header.Height = 32
    if (Get-Command Set-HeaderStyle -ErrorAction SilentlyContinue) { Set-HeaderStyle -App $App -Label $header } else { $header.ForeColor = $App.Theme.Title }

    $sub = New-Object System.Windows.Forms.Label
    $sub.Dock = 'Top'; $sub.Height = 22; $sub.ForeColor = $App.Theme.Muted
    $sub.Text = 'Self-training and discovery console for AD, SCCM, Citrix and vCenter - one copy you carry from domain to domain.'

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = 'Fill'; $panel.FlowDirection = 'TopDown'; $panel.WrapContents = $false; $panel.AutoScroll = $true
    $panel.BackColor = $App.Theme.Surface; $panel.Padding = New-Object System.Windows.Forms.Padding(2, 8, 2, 8)

    $wrapWidth = 780
    function Add-Section([string]$title) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $title; $l.AutoSize = $true; $l.Margin = New-Object System.Windows.Forms.Padding(0, 12, 0, 4)
        if (Get-Command Set-SectionStyle -ErrorAction SilentlyContinue) { Set-SectionStyle -App $App -Label $l } else { $l.ForeColor = $App.Theme.Section }
        $panel.Controls.Add($l)
    }
    function Add-Bullet([string]$text) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = [char]0x2022 + '  ' + $text
        $l.AutoSize = $true; $l.MaximumSize = New-Object System.Drawing.Size($wrapWidth, 0)
        $l.Margin = New-Object System.Windows.Forms.Padding(14, 1, 0, 1); $l.ForeColor = $App.Theme.Text
        $panel.Controls.Add($l)
    }

    Add-Section 'What this is'
    Add-Bullet 'A study plan built from the IT Ops Discovery master list: what to learn and check, why it matters, how to find out - with your progress kept per domain.'
    Add-Bullet 'Read-only discovery scripts for AD, SCCM, Citrix and vCenter, run from here, with the output kept and compared run to run.'

    Add-Section 'The tabs'
    Add-Bullet 'Tasks - the master list (GEN-, AD-, CM-, CTX-, VC-). Status, Last done and Notes per domain; recurring tasks show when they are due. Add your own tasks or edit shipped ones.'
    Add-Bullet 'Questions - what to ask people (and who). Your answers are kept per domain.'
    Add-Bullet 'Discovery - run a script for the active domain. The command window shows the call and the whole script first. Save script as .ps1 / Import output folder for servers where this app cannot run (a Delivery Controller, a StoreFront server).'
    Add-Bullet 'Results - every run: open a CSV in a filterable grid, read text output, compare a file with the previous run (rows added / removed).'
    Add-Bullet 'Data - where the data is, and packs to move it.'
    Add-Bullet 'Environment - one environment per domain: the Domain field (progress and answers are kept under it) and the Discovery page (domains, site code, Delivery Controller, vCenters).'

    Add-Section 'Your data travels with the EXE'
    Add-Bullet 'Everything is kept in the OpsTrainerData folder beside the EXE: progress, answers, your tasks, discovery output, settings and logs. Copy the EXE folder and it all goes along.'
    Add-Bullet 'If that folder cannot be written (a read-only share), this computer''s %LOCALAPPDATA%\OpsTrainerData is used instead - the status bar and the Data tab say which.'
    Add-Bullet 'Packs (Data tab): one encrypted file (AES-256, passphrase typed each time) to carry data between copies. Import merges - the newer item wins, existing discovery runs are never overwritten.'

    Add-Section 'Rules the scripts follow'
    Add-Bullet 'Read-only: Get- / Test- / query commands only. Nothing in this app changes AD, SCCM, Citrix or vCenter.'
    Add-Bullet 'Windows PowerShell 5.1, with no modules beyond RSAT, the CM console module, the Citrix SDK and PowerCLI.'
    Add-Bullet 'Discovery output holds account names, IPs and host names: it stays in the data folder (and in packs you make). Review before sharing anything.'
    Add-Bullet 'Base version-specific conclusions on what the CSVs show (Results), not on assumptions.'

    Add-Section 'Builds'
    Add-Bullet 'OpsTrainerDev.exe - the developer build (holds the source: keep it to yourself). OpsTrainerLite.exe - the sealed build to carry around (user or admin password).'
    Add-Bullet 'Build-App.cmd builds both. The engine is AppTemplate - see the template README for Build Lite, Open and More.'

    # Dock order: Fill first (back), then the Top bands.
    $Page.Controls.Add($panel)
    $Page.Controls.Add($sub)
    $Page.Controls.Add($header)
}
