# SAM_AppCreate.psm1   (LITE TIER)
#
# Creating an application in SCCM from an application config (the JSON shape
# Export-SamAppToJson writes). Used by Create Application Update and by
# "Create from JSON..." on the Software tab.
#   Get-SamAppCreateSpec      -> every parameter New-CMApplication /
#                                Add-CMScriptDeploymentType get (built once, so the
#                                command window shows exactly what runs)
#   Get-SamCreateCommandText  -> the command window text
#   New-SamSccmAppFromConfig  -> creates it (removes a half-made application)
#   Invoke-SamCreateFromJson  -> pick JSON file(s), confirm, create
#   Invoke-SamAfterSccmChange -> reload the caches and the tabs after a change

function Invoke-SamAfterSccmChange {
    Update-SamCoreCache
    Update-SamDeviceCounts
    Invoke-SamRenderViews
}

function Get-SamAllowed {
    param($Value, $Allowed, [string]$Default)
    foreach ($a in @($Allowed)) { if ([string]$Value -eq $a) { return $a } }
    return $Default
}

# Everything New-SamSccmAppFromConfig passes to the ConfigMgr cmdlets, built once
# so the command window (Get-SamCreateCommandText) shows exactly what runs.
# Returns Ok / Error / Name / Content / App (New-CMApplication) / DT
# (Add-CMScriptDeploymentType) / Folder / Warnings.
function Get-SamAppCreateSpec {
    param($Config, [switch]$SkipContentCheck)
    $S = $global:SAM
    $app = $Config.Application; $dt = $Config.DeploymentType; $pc = $Config.PathConfiguration
    $name = [string]$app.Name
    $spec = [pscustomobject]@{ Ok = $false; Error = ''; Name = $name; Content = ''; App = $null; DT = $null; Folder = [string]$app.FolderPath; Warnings = (New-Object System.Collections.ArrayList) }

    if (-not $name -or -not $app.SoftwareVersion) { $spec.Error = 'Application.Name / SoftwareVersion missing in JSON'; return $spec }
    if (-not $dt -or -not $dt.InstallCommand)      { $spec.Error = 'No DeploymentType / InstallCommand in JSON'; return $spec }
    $detection = if ($dt.DetectionMethod) { [string]$dt.DetectionMethod.ScriptText } else { '' }
    if (-not $detection) { $spec.Error = 'No detection script in JSON (script detection is required)'; return $spec }

    # The deployment type's content location; else <Repository>\<AppBaseName>\<Version>\
    $content = [string]$dt.ContentLocation
    if (-not $content) { $content = [IO.Path]::Combine($S.Settings.RepositoryPath, [string]$pc.AppBaseName, [string]$pc.CurrentVersion) }
    $content = $content.TrimEnd('\') + '\'
    $spec.Content = $content
    if (-not $SkipContentCheck -and -not (Test-SamFolderHasFiles $content)) { $spec.Error = "Content not found: $content (copy the files there first)"; return $spec }

    $p = @{
        Name            = $name
        LocalizedName   = $(if ($app.LocalizedName) { [string]$app.LocalizedName } else { $name })
        SoftwareVersion = [string]$app.SoftwareVersion
        ReleaseDate     = (Get-Date).Date      # must be [DateTime]; a string causes "Invalid operation"
    }
    if ($app.Publisher -and ([string]$app.Publisher).Trim())     { $p['Publisher']   = ([string]$app.Publisher).Trim() }
    if ($app.Description -and ([string]$app.Description).Trim()) { $p['Description'] = ([string]$app.Description).Trim() }
    $kw = @($app.Keywords | Where-Object { $_ -and ([string]$_).Trim() } | ForEach-Object { ([string]$_).Trim() })
    if ($kw.Count) { $p['Keyword'] = $kw -join '; ' }

    $icon = [string]$app.IconLocation
    if ($icon) {
        if ([IO.File]::Exists($icon)) {
            $len = (New-Object IO.FileInfo $icon).Length
            $ext = [IO.Path]::GetExtension($icon).ToLower()
            if ($len -gt 0 -and $len -lt 5MB -and @('.ico', '.png', '.jpg', '.jpeg', '.gif', '.bmp') -contains $ext) { $p['IconLocationFile'] = $icon }
            else { [void]$spec.Warnings.Add("Icon rejected ($ext, $len bytes) - creating without icon") }
        }
        else { [void]$spec.Warnings.Add("Icon not found: $icon - creating without icon") }
    }
    $spec.App = $p

    $dtParams = @{
        ApplicationName          = $name
        DeploymentTypeName       = $(if ($dt.DeploymentTypeName) { [string]$dt.DeploymentTypeName } else { $name })
        InstallCommand           = [string]$dt.InstallCommand
        ContentLocation          = $content
        ScriptLanguage           = (Get-SamAllowed $dt.DetectionMethod.ScriptLanguage @('PowerShell', 'VBScript', 'JavaScript') 'PowerShell')
        ScriptText               = $detection
        InstallationBehaviorType = (Get-SamAllowed $dt.InstallationBehavior.Type @('InstallForSystem', 'InstallForUser', 'InstallForSystemIfResourceIsDeviceOtherwiseInstallForUser') 'InstallForSystem')
        LogonRequirementType     = (Get-SamAllowed $dt.LogonRequirement.Type @('OnlyWhenNoUserLoggedOn', 'OnlyWhenUserLoggedOn', 'WhetherOrNotUserLoggedOn') 'WhetherOrNotUserLoggedOn')
        UserInteractionMode      = (Get-SamAllowed $dt.UserInteraction.Mode @('Normal', 'Hidden', 'Maximized', 'Minimized') 'Hidden')
        RebootBehavior           = (Get-SamAllowed $dt.RebootBehavior.Type @('BasedOnExitCode', 'NoAction', 'ForceReboot', 'ProgramReboot') 'BasedOnExitCode')
    }
    if ($dt.UninstallCommand) { $dtParams['UninstallCommand'] = [string]$dt.UninstallCommand }
    if ($dt.RepairCommand)    { $dtParams['RepairCommand']    = [string]$dt.RepairCommand }
    if ($dt.ExecutionTime) {
        if ([int]$dt.ExecutionTime.MaximumMinutes -gt 0)   { $dtParams['MaximumRuntimeMins']   = [int]$dt.ExecutionTime.MaximumMinutes }
        if ([int]$dt.ExecutionTime.EstimatedMinutes -gt 0) { $dtParams['EstimatedRuntimeMins'] = [int]$dt.ExecutionTime.EstimatedMinutes }
    }

    $spec.DT = $dtParams
    $spec.Ok = $true
    return $spec
}

# The command window text for creating these applications (from their JSON).
function Get-SamCreateCommandText {
    param($Configs, [switch]$SkipContentCheck)
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($cfg in @($Configs)) {
        $spec = Get-SamAppCreateSpec -Config $cfg -SkipContentCheck:$SkipContentCheck
        if (-not $spec.Ok) { $lines.Add("# $($spec.Name): not created - $($spec.Error)"); continue }
        $lines.Add('')
        $lines.Add("# ---- $($spec.Name)")
        $lines.Add('$app = ' + (Format-SamCode $spec.App))
        $lines.Add('New-CMApplication @app')
        $lines.Add('$dt = ' + (Format-SamCode $spec.DT))
        $lines.Add('Add-CMScriptDeploymentType @dt   # on failure the app removes the half-made application')
        if ($spec.Folder) { $lines.Add('Move-CMObject -InputObject (Get-CMApplication -Name ' + (Format-SamCode $spec.Name) + ') -FolderPath ' + (Format-SamCode ("$($global:SAM.Settings.SiteCode):\Application\$($spec.Folder)"))) }
    }
    return (Get-SamCmCode -Lines $lines -Note 'If New-CMApplication rejects an optional value, the app retries without it (and logs which one).')
}

function New-SamSccmAppFromConfig {
    param($Config)
    $S = $global:SAM
    $app = $Config.Application
    $spec = Get-SamAppCreateSpec -Config $Config
    if (-not $spec.Ok) { Write-SamLog "  $($spec.Error)" -Level Error; return $false }
    $name = $spec.Name
    $content = $spec.Content
    Write-SamLog "  Content: $content"
    foreach ($w in $spec.Warnings) { Write-SamLog "  $w" -Level Warning }
    $p = $spec.App
    $dtParams = $spec.DT
    Write-SamLog ('  New-CMApplication parameters: ' + (($p.Keys | Sort-Object) -join ', '))

    $newApp = Invoke-SamCM {
        try { New-CMApplication @p -ErrorAction Stop }
        catch {
            Write-SamLog "  New-CMApplication failed: $($_.Exception.Message)" -Level Warning
            $result = $null
            foreach ($k in @('ReleaseDate', 'Keyword', 'IconLocationFile', 'Description', 'Publisher')) {
                if (-not $p.ContainsKey($k)) { continue }
                [void]$p.Remove($k)
                Write-SamLog "  Retrying without -$k ..." -Level Warning
                try {
                    $result = New-CMApplication @p -ErrorAction Stop
                    Write-SamLog "  Created without -$k - that parameter caused the error; set it manually." -Level Warning
                    break
                }
                catch { Write-SamLog "    Still failing: $($_.Exception.Message)" -Level Warning }
            }
            $result
        }
    }
    if (-not $newApp) { Write-SamLog '  Application could not be created.' -Level Error; return $false }
    Write-SamLog '  Application created' -Level Success

    $dtOk = Measure-SamStep "  Add deployment type ($name)" {
        Invoke-SamCM {
            try { $null = Add-CMScriptDeploymentType @dtParams -ErrorAction Stop; $true }
            catch {
                Write-SamLog "  Add-CMScriptDeploymentType failed: $($_.Exception.Message)" -Level Error
                Write-SamLog '  Removing the partially created application...' -Level Warning
                Remove-CMApplication -Name $name -Force -ErrorAction SilentlyContinue
                $false
            }
        }
    }
    if (-not $dtOk) { return $false }
    Write-SamLog '  Deployment type created' -Level Success

    if ($app.FolderPath) {
        $folder = Resolve-SamSccmFolder ([string]$app.FolderPath)
        if ($folder) {
            try {
                Invoke-SamCM {
                    $fresh = Get-CMApplication -Name $name -ErrorAction Stop
                    Move-CMObject -InputObject $fresh -FolderPath "$($S.Settings.SiteCode):\Application\$folder" -ErrorAction Stop
                }
                Write-SamLog "  Moved to folder: $folder" -Level Success
            }
            catch { Write-SamLog "  Could not move to folder '$folder': $($_.Exception.Message)" -Level Warning }
        }
        else { Write-SamLog "  Folder '$($app.FolderPath)' not found in site $($S.Settings.SiteCode) - left in the root" -Level Warning }
    }
    try { $S.App.LogAction("Created application '$name' from JSON") } catch { }
    return $true
}

# JSON files of THIS site in the JSON folder (Local Root), picked in a file dialog.
function Select-SamJsonFiles {
    param([string]$Title, [switch]$Multi)
    $root = [string]$global:SAM.Settings.LocalRootResolved
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = $Title
    $dlg.Filter = 'Application JSON (*.json)|*.json'
    $dlg.Multiselect = [bool]$Multi
    if ($root -and [IO.Directory]::Exists($root)) { $dlg.InitialDirectory = $root }
    try {
        if ($dlg.ShowDialog((Get-SamOwnerForm)) -ne [System.Windows.Forms.DialogResult]::OK) { return @() }
        return @($dlg.FileNames)
    }
    finally { $dlg.Dispose() }
}

# Valid application JSON files as rows (BaseName, JsonPath, JsonFile, Config, AppName, Site).
function Get-SamJsonRows {
    param($Paths)
    foreach ($p in @($Paths)) {
        if (-not $p) { continue }
        try {
            $c = Read-SamAppConfig $p
            if ($c.ConfigType -ne 'SCCM Application Configuration') { Write-SamLog "  Not an application JSON: $p" -Level Warning; continue }
            [pscustomobject]@{
                BaseName = [string]$c.PathConfiguration.AppBaseName; JsonPath = $p; JsonFile = [IO.Path]::GetFileName($p)
                Config = $c; AppName = [string]$c.Application.Name; Site = (Get-SamJsonSite $c); Error = ''
            }
        }
        catch { Write-SamLog "  Could not read $p : $($_.Exception.Message)" -Level Warning }
    }
}

function Invoke-SamCreateFromJson {
    $S = $global:SAM
    $rows = @(Get-SamJsonRows (Select-SamJsonFiles -Title 'Create from JSON - pick application JSON file(s)' -Multi))
    if (-not $rows.Count) { return }
    $ok = @()
    foreach ($r in $rows) {
        if ($r.Site -and $r.Site -ne $S.Settings.SiteCode) { Write-SamLog "  $($r.JsonFile) is for site $($r.Site), not $($S.Settings.SiteCode) - skipped (use Copy JSON to environment)." -Level Warning; continue }
        if ($S.Cache.AppsByName.ContainsKey($r.AppName)) { Write-SamLog "  '$($r.AppName)' already exists in SCCM - skipped." -Level Warning; continue }
        $ok += $r
    }
    if (-not $ok.Count) { return }
    $check = @($ok | ForEach-Object { [pscustomobject]@{ Key = $_.AppName; Base = $_.BaseName; Version = [string]$_.Config.Application.SoftwareVersion } })
    $allowed = @(Confirm-SamNoNewerVersion -Items $check -Action 'create')
    $ok = @($ok | Where-Object { $allowed -contains $_.AppName })
    if (-not $ok.Count) { return }
    $lines = $ok | ForEach-Object { '{0}   (folder: {1})' -f $_.AppName, $(if ($_.Config.Application.FolderPath) { $_.Config.Application.FolderPath } else { 'root' }) }
    $code = Get-SamCreateCommandText -Configs @($ok | ForEach-Object { $_.Config })
    if (-not (Confirm-SamBatch 'Create from JSON' "Create these applications in site $($S.Settings.SiteCode)?" $lines -Code $code)) { return }
    $n = 0; $done = 0
    foreach ($r in $ok) {
        $n++; Set-SamProgress $n $ok.Count 'Create'
        Write-SamLog "[$($r.AppName)] Creating in SCCM from $($r.JsonFile)"
        if (Measure-SamStep "Create: $($r.AppName)" { New-SamSccmAppFromConfig -Config $r.Config }) { $done++ }
    }
    Write-SamLog "Create finished: $done of $($ok.Count) succeeded" -Level Success
    Invoke-SamAfterSccmChange
}
