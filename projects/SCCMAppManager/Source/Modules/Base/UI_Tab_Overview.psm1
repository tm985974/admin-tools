# UI_Tab_Overview.psm1   (BASE TIER - project-owned)
#
# The Overview tab: what SCCM App Manager does and how to use it.

function New-OverviewTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabPage]$Page,
        [Parameter(Mandatory)] $App
    )

    $header = New-Object System.Windows.Forms.Label
    $header.Text = 'SCCM App Manager'; $header.Dock = 'Top'; $header.Height = 32
    if (Get-Command Set-HeaderStyle -ErrorAction SilentlyContinue) { Set-HeaderStyle -App $App -Label $header } else { $header.ForeColor = $App.Theme.Title }

    $sub = New-Object System.Windows.Forms.Label
    $sub.Dock = 'Top'; $sub.Height = 22; $sub.ForeColor = $App.Theme.Muted
    $sub.Text = "Application lifecycle, collections and devices for ConfigMgr sites.   Active environment: $($App.ActiveLabel)"

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = 'Fill'; $panel.FlowDirection = 'TopDown'; $panel.WrapContents = $false; $panel.AutoScroll = $true
    $panel.BackColor = $App.Theme.Surface; $panel.Padding = New-Object System.Windows.Forms.Padding(2, 8, 2, 8)

    $wrapWidth = 900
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

    Add-Section 'Environments = sites'
    Add-Bullet 'Each environment is one SCCM site (A30, CA1 ...). Pick it on the Environment tab; every SCCM tab then works on that site.'
    Add-Bullet 'Environment > SCCM Site: site code, SMS Provider server, JSON folder, Repository / Icons paths, test collection, DP group. Test connection checks them.'
    Add-Bullet 'Environment > General: Log & data path (UNC). If it cannot be reached within 1.5 seconds, logs go to the Settings folder beside the EXE instead; leave it blank to always use that folder.'

    Add-Section 'Update an application to a new version'
    Add-Bullet 'Software tab > right-click the application > Create Application Update... Works for any application with one Script deployment type and a detection script.'
    Add-Bullet 'Pick the new installer (MSI, EXE, PS1 ...). The version is read from the file (MSI ProductVersion, EXE product version, else the file name); type it when it is not found.'
    Add-Bullet 'Settings page: current vs new name, version, detection version (the $displayversion line of the detection script), content folder, commands, detection script. Apply version re-makes them.'
    Add-Bullet 'Files page: every file of the current content folder is copied except the old installer (found from the install command or the launcher script it runs); the new installer goes in its place.'
    Add-Bullet 'References page: lines in wrapper scripts and other text files that name the old installer, version or ProductCode, each with its own tick. ProductCode changes inside scripts start unticked (an uninstall of the old version must keep the old code).'
    Add-Bullet 'Create shows the exact PowerShell first, then makes the folder, copies, edits the NEW copies, and creates the application in the same SCCM folder with the same icon (optional: supersede, distribute content). The old application and folder are not changed.'
    Add-Bullet 'Not copied yet: requirements, dependencies and custom return codes - the window lists the ones the old application has, so you can add them in the console.'

    Add-Bullet 'Detect this version or newer (on by default for the standard detection script): a device that is already newer counts as installed, so nothing is downgraded.'

    Add-Section 'Deploy to production'
    Add-Bullet 'Workflow: Create Application Update -> deploy it to your test collection yourself (Deploy...) -> right-click it > Deploy to production...'
    Add-Bullet 'It copies the previous version''s deployments (same collections, Required / Available; test collections left out). Collections are never changed by an update - only which version is deployed to them.'
    Add-Bullet 'A collection with a version in its name (Firefox ESR != 140.17.0) is swapped for the version-free one: Required -> <name> Installed, Available -> <name> Not Installed.'
    Add-Bullet 'New software: choose Available to all (Required to <name> Installed, Available to <name> Not Installed) or Licensed (Available to <name> Available, a collection you add devices to). Missing collections are created (admin): Installed by an installed-software query, Not Installed = the collection you pick minus Installed, Available empty.'
    Add-Bullet 'Then the older versions'' production deployments are deleted (admin) - an old Required deployment would otherwise put the old version back. Settings: Environment > SCCM Site (test folder, everyone collection, folder, deadline days).'

    Add-Bullet 'Right-click > Check product collections...: shows the product''s Installed / Not Installed / Available collections and creates the missing ones (admin) without deploying; lists its old per-version collections to delete.'

    Add-Section 'JSON files (optional)'
    Add-Bullet 'Export to JSON saves an application as <JSON folder>\<App>_<SITE>.json (a snapshot). Create from JSON creates applications from such files; Copy JSON to environment makes one for another site with its paths re-pointed.'

    Add-Section 'Software, Collections, Devices'
    Add-Bullet 'Every row is shown by default. Type in Filter to narrow down, click a column header to sort, select several rows with Ctrl / Shift.'
    Add-Bullet 'Software: deployments, targeted / installed / failed counts (from SCCM deployment summaries - they can lag a few minutes). Right-click: Create Application Update, deploy, deployments, device status, export to JSON, content.'
    Add-Bullet 'Collections: members and deployment counts. Double-click for members with install status. Right-click: add devices, deploy software to it, deployments, update membership.'
    Add-Bullet 'Devices: collections and targeted deployments per device. Select devices, right-click > Add to collection... to add them as direct members.'
    Add-Bullet 'Refresh (or F5) reloads from SCCM. Export CSV saves the rows shown. Activity... shows the activity log.'

    Add-Section 'Admin password'
    Add-Bullet 'Adds: remove devices from collections, delete deployments, retire / reinstate / delete applications, new / rename / delete collections, delete device records, clear PXE deployments.'
    Add-Bullet 'Every change made in SCCM is written to the environment''s action log (Logs\<environment>.log).'

    Add-Section 'Requirements'
    Add-Bullet 'Reading SCCM uses CIM (DCOM) to the SMS Provider - no console needed. Create, deploy, export and content actions use the ConfigMgr console''s PowerShell module, loaded the first time it is needed.'

    $Page.Controls.Add($panel)
    $Page.Controls.Add($sub)
    $Page.Controls.Add($header)
}
