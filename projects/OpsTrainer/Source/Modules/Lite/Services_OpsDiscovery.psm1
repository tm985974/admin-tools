# Services_OpsDiscovery.psm1   (LITE TIER)
#
# Runs the read-only discovery scripts (Services_OpsScripts) in a background
# runspace, so the window stays usable during a run that can take many minutes.
# The UI polls with a timer: Receive-OpsDiscoveryRun returns the new output lines
# and appends them to run.log in the run folder.
#
#   Get-OpsDiscoveryParams -App -Platform        -> @{ Params; Missing; Text }   (from Environment > Discovery)
#   New-OpsRunFolder       -App -Platform        -> <Data>\Discovery\<domain>\<Platform>\<yyyyMMdd_HHmm>
#   Start-OpsDiscoveryRun  -App -Platform -Params -OutPath
#   Receive-OpsDiscoveryRun -Run                 -> new output lines (strings)
#   Stop-OpsDiscoveryRun / Complete-OpsDiscoveryRun
#   Get-OpsRunFolders      -App [-EnvKey] [-Platform]
#   Read-OpsCredential     -Title -Message       -> [pscredential] or $null (own dialog: no host prompt here)

$script:OpsPlatforms = @('AD', 'SCCM', 'Citrix', 'vCenter')
function Get-OpsPlatforms { return $script:OpsPlatforms }

function Split-OpsList {
    [CmdletBinding()]
    param([string]$Text)
    return @(([string]$Text) -split '[,;\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Get-OpsSettingInt {
    # A whole-number value ($Default when blank or not a number).
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Value, [int]$Default = 0)
    $n = 0
    if ([int]::TryParse(([string]$Value).Trim(), [ref]$n) -and $n -gt 0) { return $n }
    return $Default
}

function Get-OpsDiscoveryParams {
    # The script parameters for the active domain (Training\Settings\<domain>.json).
    # -OutPath and -NoTranscript are added by the runner. Missing = what must be filled in first.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Platform, [hashtable]$Settings = $null)
    if (-not $Settings) { $Settings = Get-OpsDomainSettings -App $App }
    $p = [ordered]@{}
    $missing = New-Object System.Collections.Generic.List[string]
    switch ($Platform) {
        'AD' {
            $d = Split-OpsList $Settings['OpsAdDomains']
            if (-not $d.Count) { $d = Split-OpsList (Get-AppSetting -App $App -Key 'Domain') }
            if ($d.Count) { $p['Domains'] = [string[]]$d }   # none: the script uses the current domain
            $p['StaleDays'] = Get-OpsSettingInt $Settings['OpsStaleDays'] 90
        }
        'SCCM' {
            $code = ([string]$Settings['OpsCmSiteCode']).Trim().ToUpper()
            $srv = ([string]$Settings['OpsCmSiteServer']).Trim()
            if ($code) { $p['SiteCode'] = $code } else { $missing.Add('the site code (e.g. P01)') }
            if ($srv) { $p['SiteServer'] = $srv } else { $missing.Add('the site server name') }
        }
        'Citrix' {
            $a = ([string]$Settings['OpsCtxAdminAddress']).Trim()
            if ($a) { $p['AdminAddress'] = $a }   # none: this computer (a Delivery Controller)
            if ([string]$Settings['OpsCtxStoreFrontOnly'] -eq 'True') { $p['StoreFrontOnly'] = $true }
        }
        'vCenter' {
            $v = Split-OpsList $Settings['OpsVcServers']
            if ($v.Count) { $p['vCenter'] = [string[]]$v } else { $missing.Add('the vCenter server name(s)') }
            $p['SnapshotAgeDays'] = Get-OpsSettingInt $Settings['OpsVcSnapshotDays'] 3
        }
    }
    return [pscustomobject]@{ Params = $p; Missing = $missing.ToArray() }
}

function Test-OpsDiscoveryReady {
    # Can the script run on THIS computer? Problems = plain-language reasons it cannot.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Platform, [hashtable]$Settings = $null)
    if (-not $Settings) { $Settings = Get-OpsDomainSettings -App $App }
    $problems = New-Object System.Collections.Generic.List[string]
    $notes = New-Object System.Collections.Generic.List[string]
    foreach ($m in @((Get-OpsDiscoveryParams -App $App -Platform $Platform -Settings $Settings).Missing)) { $problems.Add("Fill in $m (above).") }
    switch ($Platform) {
        'AD' {
            if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) { $problems.Add('The Active Directory PowerShell module (RSAT) is not installed on this computer.') }
            if (-not (Get-Module -ListAvailable -Name GroupPolicy)) { $notes.Add('No GroupPolicy module here: the GPO sections will be skipped.') }
            if (-not (Get-Module -ListAvailable -Name DnsServer)) { $notes.Add('No DnsServer module here: the DNS sections will be skipped.') }
            if (-not (Get-Command repadmin -ErrorAction SilentlyContinue)) { $notes.Add('repadmin / dcdiag are not here (they come with RSAT AD DS tools): those text checks will be empty.') }
        }
        'SCCM' {
            if (-not $env:SMS_ADMIN_UI_PATH) { $problems.Add('The SCCM console is not installed on this computer. Install it, or use "Save script as .ps1" and run it where the console is.') }
        }
        'Citrix' {
            $sf = Test-Path 'C:\Program Files\Citrix\Receiver StoreFront\PowerShellSDK\Modules\Citrix.StoreFront'
            $sdk = [bool](Get-Module -ListAvailable -Name 'Citrix*') -or [bool](Get-PSSnapin -Registered -Name 'Citrix*' -ErrorAction SilentlyContinue)
            if ([string]$Settings['OpsCtxStoreFrontOnly'] -eq 'True') { if (-not $sf) { $problems.Add('StoreFront only is ticked, but this computer is not a StoreFront server.') } }
            elseif (-not $sdk) { $problems.Add('The Citrix PowerShell SDK is not on this computer (it comes with Citrix Studio, or run it on a Delivery Controller - "Save script as .ps1").') }
        }
        'vCenter' {
            if (-not (Get-Module -ListAvailable -Name 'VMware.VimAutomation.Core')) { $problems.Add('VMware PowerCLI is not installed on this computer (Install-Module VMware.PowerCLI from an approved source), or run the saved script where it is.') }
        }
    }
    return [pscustomobject]@{ Ready = ($problems.Count -eq 0); Problems = $problems.ToArray(); Notes = $notes.ToArray() }
}

function Get-OpsDetectCode {
    # Read-only code that looks for this platform's settings on this computer / in AD.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Platform)
    switch ($Platform) {
        'SCCM' { return @'
# Look for the SCCM site (read-only): the console's last connection, the client on this PC, AD
$found = @()
try {
    foreach ($k in @(Get-ChildItem 'HKCU:\Software\Microsoft\ConfigMgr10\AdminUI\MRU' -ErrorAction Stop)) {
        $v = Get-ItemProperty -LiteralPath $k.PSPath
        $srv = @($v.ServerName, $v.Server, $v.MachineName) | Where-Object { $_ } | Select-Object -First 1
        if ($srv -or $v.SiteCode) { $found += [pscustomobject]@{ From = 'SCCM console (last connection)'; SiteCode = [string]$v.SiteCode; Server = [string]$srv } }
    }
} catch { }
try {
    foreach ($a in @(Get-CimInstance -Namespace root\ccm -ClassName SMS_Authority -ErrorAction Stop)) {
        $found += [pscustomobject]@{ From = 'SCCM client on this PC (management point)'; SiteCode = ([string]$a.Name -replace '^SMS:', ''); Server = [string]$a.CurrentManagementPoint }
    }
} catch { }
try {
    Import-Module ActiveDirectory -ErrorAction Stop
    $dn = (Get-ADDomain).DistinguishedName
    foreach ($o in @(Get-ADObject -SearchBase "CN=System Management,CN=System,$dn" -LDAPFilter '(objectClass=mSSMSManagementPoint)' -Properties mSSMSSiteCode, dNSHostName -ErrorAction Stop)) {
        $found += [pscustomobject]@{ From = 'AD (published management point)'; SiteCode = [string]$o.mSSMSSiteCode; Server = [string]$o.dNSHostName }
    }
} catch { }
$found
'@ }
        'Citrix' { return @'
# Look for a Citrix Delivery Controller (read-only): this computer, or the VDA settings on it
$found = @()
if (Get-Service -Name BrokerService -ErrorAction SilentlyContinue) { $found += [pscustomobject]@{ From = 'This computer is a Delivery Controller'; Server = $env:COMPUTERNAME } }
foreach ($p in 'HKLM:\SOFTWARE\Citrix\VirtualDesktopAgent', 'HKLM:\SOFTWARE\Policies\Citrix\VirtualDesktopAgent') {
    $l = (Get-ItemProperty -Path $p -Name ListOfDDCs -ErrorAction SilentlyContinue).ListOfDDCs
    foreach ($s in @([string]$l -split '[\s,;]+' | Where-Object { $_ })) { $found += [pscustomobject]@{ From = 'VDA settings on this computer'; Server = $s } }
}
$found
'@ }
        default { return '' }
    }
}

function Get-OpsLatestRun {
    # The newest run folder of a platform for a domain (or $null): @{ Env; Platform; Name; Path; Info; Previous }
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Platform, [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    $runs = @(Get-OpsRunFolders -App $App -EnvKey $EnvKey -Platform $Platform)
    if (-not $runs.Count) { return $null }
    $r = $runs[0]
    $info = $null; try { $info = Read-OpsJson -Path (Join-Path $r.Path 'run.json') } catch { }
    return [pscustomobject]@{ Env = $r.Env; Platform = $r.Platform; Name = $r.Name; Path = $r.Path; Info = $info; Previous = $(if ($runs.Count -gt 1) { $runs[1] } else { $null }); Count = $runs.Count }
}

function Format-OpsCallText {
    # "Discover-AD.ps1 -Domains 'a','b' -OutPath '...' -NoTranscript" - how the script is called.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Platform, [Parameter(Mandatory)] $Params)
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add('.\' + (Get-OpsDiscoveryScriptName -Platform $Platform))
    foreach ($k in $Params.Keys) {
        $v = $Params[$k]
        if ($v -is [System.Management.Automation.PSCredential]) { $parts.Add("-$k (Get-Credential)   # asked in a dialog, never shown"); continue }
        if ($v -is [bool] -or $v -is [System.Management.Automation.SwitchParameter]) { if ($v) { $parts.Add("-$k") }; continue }
        $parts.Add("-$k " + (Format-AppCommandValue $v))
    }
    return ($parts -join ' ')
}

function Get-OpsDiscoveryCommandText {
    # What the command window shows before a run: the call, then the whole script.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Platform, [Parameter(Mandatory)] $Params)
    $name = Get-OpsDiscoveryScriptName -Platform $Platform
    return ("# Runs $name (read-only) in the background, with these parameters:`r`n" +
            (Format-OpsCallText -Platform $Platform -Params $Params) + "`r`n`r`n" +
            "# ---- $name ----`r`n" + ((Get-OpsDiscoveryScript -Platform $Platform) -replace "`r?`n", "`r`n"))
}

# ---- run folders -------------------------------------------------------------------

function Get-OpsDiscoveryRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App)
    return (Get-OpsPath -App $App 'Discovery')
}

function New-OpsRunFolder {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Platform, [string]$Suffix = '', [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    $base = Join-Path (Join-Path (Get-OpsDiscoveryRoot -App $App) $EnvKey) $Platform
    $stamp = (Get-Date).ToString('yyyyMMdd_HHmm') + $Suffix
    $path = Join-Path $base $stamp; $n = 2
    while (Test-Path -LiteralPath $path) { $path = Join-Path $base ("{0}_{1}" -f $stamp, $n); $n++ }
    [void](New-Item -ItemType Directory -Path $path -Force)
    return $path
}

function Get-OpsRunFolders {
    # Run folders, newest first: [pscustomobject]@{ Env; Platform; Name; Path }
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string]$EnvKey = '', [string]$Platform = '')
    $root = Get-OpsDiscoveryRoot -App $App
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    $envs = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { -not $EnvKey -or $_.Name -eq $EnvKey })
    $out = foreach ($e in $envs) {
        foreach ($p in @(Get-ChildItem -LiteralPath $e.FullName -Directory -ErrorAction SilentlyContinue | Where-Object { -not $Platform -or $_.Name -eq $Platform })) {
            foreach ($r in @(Get-ChildItem -LiteralPath $p.FullName -Directory -ErrorAction SilentlyContinue)) {
                [pscustomobject]@{ Env = $e.Name; Platform = $p.Name; Name = $r.Name; Path = $r.FullName }
            }
        }
    }
    return @($out | Sort-Object -Property Name -Descending)
}

function Write-OpsRunInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] $Info)
    try { Write-OpsJson -Path (Join-Path $Path 'run.json') -Object $Info } catch { }
}

# ---- the background run ------------------------------------------------------------

function Start-OpsDiscoveryRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $App,
        [Parameter(Mandatory)] [string]$Platform,
        [Parameter(Mandatory)] $Params,
        [Parameter(Mandatory)] [string]$OutPath
    )
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    try { $iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass } catch { }
    $rs = [runspacefactory]::CreateRunspace($iss)
    $rs.ApartmentState = [System.Threading.ApartmentState]::STA
    $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
    $rs.Open()

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript((Get-OpsDiscoveryScript -Platform $Platform))
    foreach ($k in $Params.Keys) { [void]$ps.AddParameter($k, $Params[$k]) }
    [void]$ps.AddParameter('OutPath', $OutPath)
    [void]$ps.AddParameter('NoTranscript', $true)

    $output = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inBuf = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inBuf.Complete()
    $log = Join-Path $OutPath 'run.log'
    $shown = [ordered]@{}
    foreach ($k in $Params.Keys) { if ($Params[$k] -isnot [System.Management.Automation.PSCredential]) { $shown[$k] = $Params[$k] } }
    $info = [ordered]@{
        Platform = $Platform; Environment = (Get-OpsEnvKey -App $App); Script = (Get-OpsDiscoveryScriptName -Platform $Platform)
        Parameters = $shown; Computer = $env:COMPUTERNAME; StartedUtc = (Get-OpsUtcNow); FinishedUtc = ''; Result = 'Running'
        App = 'Ops Trainer ' + $App.Version
    }
    Write-OpsRunInfo -Path $OutPath -Info $info
    $head = "Ops Trainer $($App.Version) - " + (Format-OpsCallText -Platform $Platform -Params $Params) + " -OutPath '$OutPath' -NoTranscript"
    [System.IO.File]::AppendAllText($log, ("[{0}] {1}`r`n" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $head), [System.Text.Encoding]::UTF8)

    $handle = $ps.BeginInvoke($inBuf, $output)
    return [pscustomobject]@{
        Platform = $Platform; OutPath = $OutPath; Log = $log; Info = $info
        PS = $ps; Runspace = $rs; Handle = $handle; Output = $output
        Started = Get-Date; Stopping = $false; Disposed = $false
    }
}

function Receive-OpsDiscoveryRun {
    # New lines from every stream since the last call (also appended to run.log).
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Run)
    if ($Run.Disposed) { return @() }
    $lines = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($i in @($Run.PS.Streams.Information.ReadAll())) { $lines.Add([string]$i.MessageData) }
        foreach ($w in @($Run.PS.Streams.Warning.ReadAll())) { $lines.Add('WARNING: ' + $w.Message) }
        foreach ($e in @($Run.PS.Streams.Error.ReadAll())) { $lines.Add('ERROR: ' + $e.ToString()) }
        foreach ($o in @($Run.Output.ReadAll())) { if ($null -ne $o) { $lines.Add([string]$o) } }
    } catch { $lines.Add('(output read failed: ' + $_.Exception.Message + ')') }
    if ($lines.Count) {
        try { [System.IO.File]::AppendAllText($Run.Log, (($lines -join "`r`n") + "`r`n"), [System.Text.Encoding]::UTF8) } catch { }
    }
    return $lines.ToArray()
}

function Test-OpsDiscoveryRunDone {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Run)
    return ($Run.Disposed -or $Run.Handle.IsCompleted)
}

function Stop-OpsDiscoveryRun {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Run)
    if ($Run.Disposed -or $Run.Handle.IsCompleted -or $Run.Stopping) { return }
    $Run.Stopping = $true
    try { [void]$Run.PS.BeginStop($null, $null) } catch { }
}

function Complete-OpsDiscoveryRun {
    # Ends the run, frees the runspace, writes run.json. Returns the result text.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Run)
    if ($Run.Disposed) { return [string]$Run.Info.Result }
    $msg = ''
    try { [void]$Run.PS.EndInvoke($Run.Handle) }
    catch {
        $ex = $_.Exception
        while ($ex.InnerException -and $ex -is [System.Management.Automation.MethodInvocationException]) { $ex = $ex.InnerException }
        $msg = [string]$ex.Message
    }
    $tail = @(Receive-OpsDiscoveryRun -Run $Run)
    $errs = 0; try { $errs = [int]$Run.PS.HadErrors } catch { }
    try { $Run.PS.Dispose() } catch { }
    try { $Run.Runspace.Dispose() } catch { }
    $Run.Disposed = $true
    $result = $(if ($Run.Stopping) { 'Stopped' } elseif ($msg) { 'Failed: ' + $msg } elseif ($errs) { 'Completed with errors (see run.log)' } else { 'Completed' })
    $Run.Info.Result = $result
    $Run.Info.FinishedUtc = (Get-OpsUtcNow)
    Write-OpsRunInfo -Path $Run.OutPath -Info $Run.Info
    try { [System.IO.File]::AppendAllText($Run.Log, ("[{0}] {1}`r`n" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $result), [System.Text.Encoding]::UTF8) } catch { }
    $Run | Add-Member -NotePropertyName Tail -NotePropertyValue $tail -Force
    return $result
}

# ---- credential dialog ---------------------------------------------------------------
# The app's runspace has no console host, so Get-Credential cannot prompt here.
# The password goes straight into a SecureString; it is never logged or shown.

function Read-OpsCredential {
    [CmdletBinding()]
    param([string]$Title = 'Credential', [string]$Message = '', [string]$UserName = '', $App)
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title; $f.FormBorderStyle = 'FixedDialog'; $f.StartPosition = 'CenterParent'
    $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.ClientSize = New-Object System.Drawing.Size(380, 170)
    $msg = New-OpsLabel -Text $Message -X 12 -Y 12
    $msg.MaximumSize = New-Object System.Drawing.Size(356, 0)
    $lu = New-OpsLabel -Text 'User name' -X 12 -Y 56
    $tu = New-Object System.Windows.Forms.TextBox; $tu.Location = New-Object System.Drawing.Point(100, 53); $tu.Width = 266; $tu.Text = $UserName
    $lp = New-OpsLabel -Text 'Password' -X 12 -Y 88
    $tp = New-Object System.Windows.Forms.TextBox; $tp.Location = New-Object System.Drawing.Point(100, 85); $tp.Width = 266; $tp.UseSystemPasswordChar = $true
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'OK'; $ok.Location = New-Object System.Drawing.Point(196, 128); $ok.Width = 80; $ok.DialogResult = 'OK'
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(286, 128); $cancel.Width = 80; $cancel.DialogResult = 'Cancel'
    $f.Controls.AddRange(@($msg, $lu, $tu, $lp, $tp, $ok, $cancel))
    $f.AcceptButton = $ok; $f.CancelButton = $cancel
    if ($UserName) { $f.Add_Shown({ $tp.Focus() }.GetNewClosure()) }
    try {
        if ($f.ShowDialog() -ne 'OK' -or -not $tu.Text.Trim()) { return $null }
        $sec = New-Object System.Security.SecureString
        foreach ($c in $tp.Text.ToCharArray()) { $sec.AppendChar($c) }
        $sec.MakeReadOnly()
        return (New-Object System.Management.Automation.PSCredential($tu.Text.Trim(), $sec))
    }
    finally { $tp.Text = ''; $f.Dispose() }
}

# ---- import output made elsewhere -------------------------------------------------------

function Get-OpsImportCommandText {
    # The copy that "Import output folder" runs (shown first in the command window).
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Source, [Parameter(Mandatory)] [string]$Destination)
    return ("# Copy discovery output made on another computer into Ops Trainer's data folder`r`n" +
            "Copy-Item -Path (Join-Path " + (Format-AppCommandValue $Source) + " '*') -Destination " + (Format-AppCommandValue $Destination) + " -Recurse -Force")
}
