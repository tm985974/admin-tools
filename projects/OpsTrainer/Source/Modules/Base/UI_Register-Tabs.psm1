# UI_Register-Tabs.psm1   (BASE TIER)
#
# Builds the main-form tabs. Called once by _AppLauncher.ps1 with the empty
# TabControl and the App context. One function per tab module keeps the Function
# Map (function -> module) meaningful:
#   Start here       -> New-OverviewTab    (Base/UI_Tab_Overview.psm1)  -- where you are, what next
#   Active Directory -> New-OpsAdTab       (Lite/UI_OpsArea.psm1)       -- Tasks / Questions / Discovery
#   SCCM             -> New-OpsSccmTab     (Lite/UI_OpsArea.psm1)
#   Citrix           -> New-OpsCitrixTab   (Lite/UI_OpsArea.psm1)
#   vSphere          -> New-OpsVsphereTab  (Lite/UI_OpsArea.psm1)
#   General          -> New-OpsGeneralTab  (Lite/UI_OpsArea.psm1)       -- Tasks / Questions / Glossary
#   Data             -> New-OpsDataTab     (Lite/UI_Tab_Data.psm1)      -- data folder, encrypted packs
#   Settings         -> New-EnvironmentTab (Base/UI_Tab_Environment.psm1) -- one environment per domain
#
# Admin-tier tabs: drop a module in Modules\Admin, define its function, and add
# it to $adminDefs below. It is built only when its function is present (admin
# password or developer build); a user-tier launch never decrypts that module.

function Register-AppTabs {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Windows.Forms.TabControl]$Tabs,
        [Parameter(Mandatory)] $App
    )

    # Apply the saved app-wide logging settings (Settings\Logging.json) first.
    if (Get-Command Initialize-AppLogging -ErrorAction SilentlyContinue) { Initialize-AppLogging -App $App }

    # Ops Trainer's journal look: larger, roomier main tabs
    if (Get-Command New-OpsFont -ErrorAction SilentlyContinue) { $Tabs.Font = New-OpsFont -Size 10.5; $Tabs.Padding = New-Object System.Drawing.Point(18, 6) }

    $defs = @(
        @{ Title = 'Start here';       Fn = 'New-OverviewTab' }
        @{ Title = 'Active Directory'; Fn = 'New-OpsAdTab' }
        @{ Title = 'SCCM';             Fn = 'New-OpsSccmTab' }
        @{ Title = 'Citrix';           Fn = 'New-OpsCitrixTab' }
        @{ Title = 'vSphere';          Fn = 'New-OpsVsphereTab' }
        @{ Title = 'General';          Fn = 'New-OpsGeneralTab' }
        @{ Title = 'Data';             Fn = 'New-OpsDataTab' }
        @{ Title = 'Settings';         Fn = 'New-EnvironmentTab' }
    )
    $adminDefs = @(
        # @{ Title = 'Admin'; Fn = 'New-AdminTab' }   # example: add admin-tier tabs here
    )

    foreach ($d in ($defs + $adminDefs)) {
        if (-not (Get-Command $d.Fn -ErrorAction SilentlyContinue)) { continue }
        $page = New-Object System.Windows.Forms.TabPage $d.Title
        if (Get-Command Initialize-TabPage -ErrorAction SilentlyContinue) { Initialize-TabPage -App $App -Page $page }
        try { & $d.Fn -Page $page -App $App }
        catch { if ($App) { $App.Log('ERROR','Tabs',"$($d.Fn) threw: $($_.Exception.Message)") } }
        $Tabs.TabPages.Add($page)
    }

    # Lazy activation: a tab can set  $Page.Tag = @{ OnActivate = { ... } }  (or use
    # Set-LazyTabBuild) and that block runs ONCE, the first time the tab is
    # selected - the window opens fast and slow work happens on first view. The
    # first activation is then replayed so handlers wired during the build still
    # see it (see Base\UI_LazyTab.psm1). Switching tabs also clears the status
    # message ($App.SetStatus).
    Enable-LazyTabActivation -Tabs $Tabs -App $App

    # CI self-test (OPSTRAINER_SELFTEST=1): open every tab and sub tab once, log it, close.
    if ($env:OPSTRAINER_SELFTEST -eq '1') { Start-OpsSelfTest -Tabs $Tabs -App $App }
}

function Start-OpsSelfTest {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Windows.Forms.TabControl]$Tabs, [Parameter(Mandatory)] $App)
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 2500
    $timer.Add_Tick({
        $timer.Stop()
        $App.Log('INFO', 'SelfTest', 'start')
        foreach ($p in @($Tabs.TabPages)) {
            try {
                $Tabs.SelectedTab = $p; [System.Windows.Forms.Application]::DoEvents()
                $App.Log('INFO', 'SelfTest', "tab $($p.Text)")
                $queue = New-Object System.Collections.Queue; $queue.Enqueue($p)
                while ($queue.Count) {
                    $c = $queue.Dequeue()
                    foreach ($k in @($c.Controls)) {
                        if ($k -is [System.Windows.Forms.TabControl] -and $k -ne $Tabs) {
                            foreach ($sp in @($k.TabPages)) { $k.SelectedTab = $sp; [System.Windows.Forms.Application]::DoEvents(); $App.Log('INFO', 'SelfTest', "  sub tab $($p.Text) > $($sp.Text)") }
                        }
                        $queue.Enqueue($k)
                    }
                }
            } catch { $App.Log('ERROR', 'SelfTest', "$($p.Text): $($_.Exception.Message)") }
        }
        $App.Log('INFO', 'SelfTest', 'done')
        try { $Tabs.FindForm().Close() } catch { }
    }.GetNewClosure())
    $timer.Start()
}
