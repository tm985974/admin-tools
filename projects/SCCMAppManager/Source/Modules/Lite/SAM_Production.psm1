# SAM_Production.psm1   (LITE TIER)
#
# Software tab > right-click > "Deploy to production..." on a new version (after you
# deployed it to a test collection yourself). Collections are never changed by an update:
# only which version is deployed to them.
#
# Where the deployments come from:
#   1. the previous version of the same application (its deployments, test collections
#      left out: the environment's test collection and any collection in the test folder).
#      A collection with a version in its name ("Firefox ESR != 140.17.0") is swapped for
#      the version-free one: Required -> "<name> Installed", Available -> "<name> Not Installed".
#   2. no previous version (new software): "<name> Installed" / "<name> Not Installed" /
#      "<name> Available" found by name; you choose Available to all or Licensed.
#   3. a collection that does not exist yet is created (admin):
#        <name> Installed      query: Installed Software ProductName like "<pattern>"
#        <name> Not Installed  members of the collection you pick, minus <name> Installed
#        <name> Available      empty, add devices by hand (licensed software)
# Then: deploy the new version to those collections (Required with a deadline, Available
# now) and delete the older versions' production deployments (admin) - an old Required
# deployment with exact-match detection would otherwise fight the new version.

function Get-SamTestCollectionSet {
    $S = $global:SAM
    $set = @{}
    if ($S.Settings.TestCollection) { $set[[string]$S.Settings.TestCollection] = $true }
    $tf = ([string]$S.Settings.TestFolder).Trim('\')
    if ($tf) {
        foreach ($c in @($S.Cache.Collections)) {
            $f = ([string]$c.Folder).Trim('\')
            if ($f -and ($f -ieq $tf -or $f -like "$tf\*" -or $f -like "*\$tf")) { $set[$c.Name] = $true }
        }
    }
    return $set
}

# "Firefox ESR != 140.17.0", "Adobe Reader DC = 26.001.21431": made for one version.
function Test-SamVersionedName {
    param([string]$Name)
    return ([string]$Name -match '(?<![\d.])\d+(\.\d+)+' -or [string]$Name -match '!=|\s=\s')
}

# "Firefox ESR" -> "Firefox ESR", "Firefox" (names to look for "<name> Installed" with).
function Get-SamProductNames {
    param([string]$BaseName)
    $words = @(([string]$BaseName).Trim() -split '\s+' | Where-Object { $_ })
    $out = New-Object System.Collections.ArrayList
    for ($n = $words.Count; $n -ge 1; $n--) { [void]$out.Add(($words[0..($n - 1)] -join ' ')) }
    return @($out.ToArray())
}

function Find-SamProductCollection {
    param($Names, [string]$Kind)
    foreach ($n in @($Names)) {
        $c = $global:SAM.Cache.CollectionsByName["$n $Kind"]
        if ($c -and $c.Type -eq 'Device') { return $c.Name }
    }
    return ''
}

function New-SamProductionRow {
    param([string]$Purpose, [string]$Collection, [string]$Kind, [string]$Source, [bool]$Auto)
    return [pscustomobject]@{ Use = $true; Purpose = $Purpose; Collection = $Collection; Kind = $Kind; Source = $Source; Auto = $Auto; Status = '' }
}

# Rows for new software (no previous version), for the chosen access.
function Set-SamProductionNewRows {
    param($Plan)
    $P = $Plan
    $rows = New-Object System.Collections.ArrayList
    $mk = {
        param($Purpose, $Kind)
        $found = Find-SamProductCollection -Names $P.Names -Kind $Kind
        if ($found) { New-SamProductionRow $Purpose $found $Kind 'found by name' $false }
        else { New-SamProductionRow $Purpose ("$($P.Prefix) $Kind") $Kind 'new collection' $true }
    }
    [void]$rows.Add((& $mk 'Required' 'Installed'))
    if ($P.Access -eq 'All') {
        [void]$rows.Add((& $mk 'Available' 'Not Installed'))
        $man = Find-SamProductCollection -Names $P.Names -Kind 'Available'
        if ($man) { [void]$rows.Add((New-SamProductionRow 'Available' $man 'Available' 'found by name' $false)) }
    }
    else { [void]$rows.Add((& $mk 'Available' 'Available')) }
    $P.Rows = @($rows.ToArray())
    Update-SamProductionStatus $P
}

# Generated names follow the name prefix; then every row's status.
function Update-SamProductionStatus {
    param($Plan)
    $P = $Plan
    $S = $global:SAM
    foreach ($r in @($P.Rows)) {
        if ($r.Auto -and $r.Kind) {
            $r.Collection = ("$(([string]$P.Prefix).Trim()) $($r.Kind)").Trim()
            $found = $S.Cache.CollectionsByName[$r.Collection]
            if ($found) { $r.Source = 'found by name' }
        }
        $c = $S.Cache.CollectionsByName[[string]$r.Collection]
        $dep = $S.Cache.DeployedTo[[string]$P.AppName]
        if ($c -and $c.Type -ne 'Device') { $r.Status = 'NOT a device collection' }
        elseif ($c -and $dep -and $dep[$c.Name] -and $P.Mode -ne 'Check') { $r.Status = 'already deployed'; $r.Use = $false }
        elseif ($c) { $r.Status = 'exists' }
        elseif ($r.Kind -and $r.Collection -eq ("$(([string]$P.Prefix).Trim()) $($r.Kind)").Trim()) { $r.Status = $(if ($P.IsAdmin) { 'will be created' } else { 'missing (admin creates it)' }) }
        else { $r.Status = 'NOT FOUND' }
    }
}

# The detection script's $displayname (for the Installed query), or ''.
function Get-SamAppDetectionName {
    param([string]$AppName)
    try {
        $dt = Invoke-SamCM { Get-CMDeploymentType -ApplicationName $AppName -ErrorAction Stop | Select-Object -First 1 }
        $x = [xml]$dt.SDMPackageXML
        $inst = $x.AppMgmtDigest.DeploymentType.Installer
        $body = Get-SamXmlArg @($inst.DetectAction.Args.Arg) 'ScriptBody'
        $m = [regex]::Match([string]$body, '(?im)^\s*\$displayname\s*=\s*["'']([^"'']*)["'']')
        if ($m.Success) { return $m.Groups[1].Value.Trim() }
    }
    catch { Write-SamLog "  Could not read the detection script of $AppName : $($_.Exception.Message)" -Level Warning }
    return ''
}

function New-SamProductionPlan {
    param($App, [string]$DisplayName = '')
    $S = $global:SAM
    $c = $S.Cache
    $test = Get-SamTestCollectionSet
    $family = @($c.AppsByBase[[string]$App.BaseName] | Where-Object { $_ -and $_.Name -ne $App.Name })
    $removes = New-Object System.Collections.ArrayList
    $prev = $null; $prevVer = ''
    foreach ($f in $family) {
        $deps = @($c.Assignments | Where-Object { $_.AppName -eq $f.Name -and -not $test[$_.Collection] })
        foreach ($d in $deps) {
            [void]$removes.Add([pscustomobject]@{ Remove = $true; Application = $f.Name; Collection = $d.Collection; Purpose = $d.Purpose; AssignmentID = $d.AssignmentID })
        }
        $v = if ($f.NameVersion) { $f.NameVersion } else { $f.Version }
        if ($deps.Count -and (-not $prev -or (Compare-SamVersion $v $prevVer) -gt 0)) { $prev = $f; $prevVer = $v }
    }
    $names = @(Get-SamProductNames $App.BaseName)
    $prefix = $(if ($names.Count) { $names[0] } else { [string]$App.Name })
    $limit = [string]$S.Settings.LimitingCollection
    if (-not $limit -and $c.CollectionsByName['All Desktop and Server Clients']) { $limit = 'All Desktop and Server Clients' }
    $days = 3; [void][int]::TryParse([string]$S.Settings.DeadlineDays, [ref]$days)

    $P = [pscustomobject]@{
        AppName = [string]$App.Name; BaseName = [string]$App.BaseName; App = $App
        Previous = $(if ($prev) { $prev.Name } else { '' }); Mode = $(if ($prev) { 'Previous' } else { 'New' }); Access = 'All'
        Names = $names; Prefix = $prefix
        ProductPattern = $(if ($DisplayName) { "%$DisplayName%" } else { "%$prefix%" })
        Everyone = $limit; Folder = [string]$S.Settings.CollectionFolder; DeadlineDays = $days
        IsAdmin = [bool](Get-Command Invoke-SamRemoveDeployments -ErrorAction SilentlyContinue)
        Rows = @(); Removes = @($removes.ToArray())
        TestDeployed = $false
    }
    $mine = $c.DeployedTo[[string]$App.Name]
    if ($mine) { foreach ($k in @($mine.Keys)) { if ($test[$k]) { $P.TestDeployed = $true } } }

    if ($prev) {
        $rows = New-Object System.Collections.ArrayList
        $seen = @{}
        foreach ($d in @($c.Assignments | Where-Object { $_.AppName -eq $prev.Name -and -not $test[$_.Collection] })) {
            $key = "$($d.Purpose)|$($d.Collection)"
            if ($seen[$key]) { continue }; $seen[$key] = $true
            if (Test-SamVersionedName $d.Collection) {
                $kind = if ($d.Purpose -eq 'Required') { 'Installed' } else { 'Not Installed' }
                $found = Find-SamProductCollection -Names $names -Kind $kind
                if ($found) { [void]$rows.Add((New-SamProductionRow $d.Purpose $found $kind "replaces '$($d.Collection)' (version in its name)" $false)) }
                else { [void]$rows.Add((New-SamProductionRow $d.Purpose "$prefix $kind" $kind "replaces '$($d.Collection)' (version in its name)" $true)) }
            }
            else { [void]$rows.Add((New-SamProductionRow $d.Purpose $d.Collection '' "as $($prev.Name)" $false)) }
        }
        $P.Rows = @($rows.ToArray())
        Update-SamProductionStatus $P
    }
    else { Set-SamProductionNewRows $P }
    return $P
}

function Get-SamProductionChecks {
    param($Plan)
    $P = $Plan
    $S = $global:SAM
    $out = New-Object System.Collections.ArrayList
    $add = { param($Level, $Text) [void]$out.Add([pscustomobject]@{ Level = $Level; Text = $Text }) }
    $use = @($P.Rows | Where-Object { $_.Use })
    if (-not $use.Count) { & $add 'Error' 'Tick at least one deployment.' }
    foreach ($r in $use) {
        if ($r.Status -eq 'NOT FOUND') { & $add 'Error' "Collection not found: '$($r.Collection)' - pick one with Change collection." }
        elseif ($r.Status -like 'missing*') { & $add 'Error' "'$($r.Collection)' does not exist; creating collections needs the admin password." }
        elseif ($r.Status -like 'NOT a device*') { & $add 'Error' "'$($r.Collection)' is not a device collection." }
    }
    $creating = @(Get-SamProductionCreates $P)
    if ($creating.Count) {
        if (-not ([string]$P.Prefix).Trim()) { & $add 'Error' 'Type the collection name prefix.' }
        $ev = $S.Cache.CollectionsByName[([string]$P.Everyone).Trim()]
        if (-not $ev -or $ev.Type -ne 'Device') { & $add 'Error' 'Pick the collection that means "everyone" (Available to all = its members).' }
        if (@($creating | Where-Object { $_.Kind -eq 'Installed' }).Count -and -not ([string]$P.ProductPattern).Trim('% ')) { & $add 'Error' 'Type the installed software name for the Installed query.' }
        foreach ($n in $creating) { & $add 'Info' "Will create '$($n.Name)': $($n.What)" }
        foreach ($mf in @(Get-SamMissingFolders $P.Folder)) { & $add 'Info' "New folder: Device Collections\$($mf.Path)" }
        if (-not ([string]$P.Folder).Trim()) { & $add 'Info' 'No folder picked: new collections go in the root of Device Collections.' }
    }
    if ($P.DeadlineDays -lt 0) { & $add 'Error' 'The deadline cannot be in the past.' }
    if (-not $P.TestDeployed) { & $add 'Warning' "$($P.AppName) is not deployed to a test collection yet." }
    $rm = @($P.Removes | Where-Object { $_.Remove })
    if (-not $P.IsAdmin -and @($P.Removes).Count) { & $add 'Warning' 'The older versions keep their deployments: deleting them needs the admin password. Delete them before the deadline (an old Required deployment would put the old version back).' }
    elseif (@($P.Removes).Count -and $rm.Count -lt @($P.Removes).Count) { & $add 'Warning' 'Some older Required deployments stay: with exact-match detection they would reinstall the old version over the new one.' }
    if ($P.Mode -eq 'Previous') { & $add 'Info' "Deployments copied from $($P.Previous) (test collections left out)." }
    else { & $add 'Info' 'No earlier version is deployed to production: new software.' }
    return @($out.ToArray())
}

# Collections to create, in order (Installed before Not Installed, which excludes it).
function Get-SamProductionCreates {
    param($Plan)
    $P = $Plan
    $S = $global:SAM
    if (-not $P.IsAdmin) { return @() }
    $prefix = ([string]$P.Prefix).Trim()
    $want = @{}
    foreach ($r in @($P.Rows | Where-Object { $_.Use -and $_.Status -eq 'will be created' })) { $want[$r.Kind] = $true }
    if ($want['Not Installed'] -and -not $S.Cache.CollectionsByName["$prefix Installed"]) { $want['Installed'] = $true }
    $out = New-Object System.Collections.ArrayList
    $ev = ([string]$P.Everyone).Trim()
    if ($want['Installed']) { [void]$out.Add([pscustomobject]@{ Kind = 'Installed'; Name = "$prefix Installed"; What = "devices with installed software like '$($P.ProductPattern)' (query, limited to '$ev')" }) }
    if ($want['Not Installed']) { [void]$out.Add([pscustomobject]@{ Kind = 'Not Installed'; Name = "$prefix Not Installed"; What = "members of '$ev' minus '$prefix Installed'" }) }
    if ($want['Available']) { [void]$out.Add([pscustomobject]@{ Kind = 'Available'; Name = "$prefix Available"; What = "empty - add devices by hand (limited to '$ev')" }) }
    return @($out.ToArray())
}

function Get-SamInstalledQuery {
    param([string]$Pattern)
    $p = ([string]$Pattern).Replace('"', '')
    return 'select SMS_R_SYSTEM.ResourceID,SMS_R_SYSTEM.ResourceType,SMS_R_SYSTEM.Name,SMS_R_SYSTEM.SMSUniqueIdentifier,SMS_R_SYSTEM.ResourceDomainORWorkgroup,SMS_R_SYSTEM.Client from SMS_R_System inner join SMS_G_System_INSTALLED_SOFTWARE on SMS_G_System_INSTALLED_SOFTWARE.ResourceID = SMS_R_System.ResourceId where SMS_G_System_INSTALLED_SOFTWARE.ProductName like "' + $p + '"'
}

function Get-SamProductionOpts {
    param($Plan)
    $now = Get-Date
    foreach ($r in @($Plan.Rows | Where-Object { $_.Use })) {
        [pscustomobject]@{
            CollectionName = $r.Collection; Purpose = $r.Purpose
            AvailableTime = $now; AvailableNow = $true
            DeadlineTime = $(if ($r.Purpose -eq 'Required') { $now.AddDays([int]$Plan.DeadlineDays) } else { $null })
            DeadlineNow = $false; TimeBase = 'LocalTime'; Distribute = $false
        }
    }
}

# Device collection folders of a path that do not exist yet, in order:
# "Software\Vendors" with only "Software" existing -> @{ Parent = '<SITE>:\DeviceCollection\Software'; Name = 'Vendors' }.
function Get-SamMissingFolders {
    param([string]$Folder)
    $site = [string]$global:SAM.Settings.SiteCode
    $parts = @(([string]$Folder).Trim().Trim('\') -split '\\' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $have = @{}
    foreach ($f in @($global:SAM.Cache.DeviceFolderPaths)) { if ($f) { $have[([string]$f).ToLower()] = $true } }
    $out = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $parts.Count; $i++) {
        $path = ($parts[0..$i] -join '\')
        if ($have[$path.ToLower()]) { continue }
        $parent = "$($site):\DeviceCollection" + $(if ($i -gt 0) { '\' + ($parts[0..($i - 1)] -join '\') } else { '' })
        [void]$out.Add([pscustomobject]@{ Parent = $parent; Name = $parts[$i]; Path = $path })
    }
    return @($out.ToArray())
}

# One new device collection folder (New-Item on the site drive).
function New-SamCmFolder {
    param([string]$Parent, [string]$Name)
    Invoke-SamCM { New-Item -Path $Parent -Name $Name -ItemType Directory -ErrorAction Stop | Out-Null }
}

# Command window lines that create the plan's missing collections.
function Get-SamCollectionCreateLines {
    param($Plan)
    $P = $Plan
    $site = [string]$global:SAM.Settings.SiteCode
    $ev = ([string]$P.Everyone).Trim()
    $lines = New-Object System.Collections.Generic.List[string]
    $creates = @(Get-SamProductionCreates $P)
    if ($creates.Count) { $lines.Add('# ---- new collections'); $lines.Add('$daily = New-CMSchedule -RecurInterval Days -RecurCount 1') }
    if ($creates.Count -and ([string]$P.Folder).Trim()) {
        foreach ($mf in @(Get-SamMissingFolders $P.Folder)) { $lines.Add("New-Item -Path $(Format-SamCode $mf.Parent) -Name $(Format-SamCode $mf.Name) -ItemType Directory   # new folder") }
    }
    foreach ($n in $creates) {
        $nm = Format-SamCode $n.Name
        if ($n.Kind -eq 'Available') { $lines.Add("New-CMDeviceCollection -Name $nm -LimitingCollectionName $(Format-SamCode $ev) -RefreshType Manual") }
        else { $lines.Add("New-CMDeviceCollection -Name $nm -LimitingCollectionName $(Format-SamCode $ev) -RefreshType Periodic -RefreshSchedule `$daily") }
        if ($n.Kind -eq 'Installed') { $lines.Add("Add-CMDeviceCollectionQueryMembershipRule -CollectionName $nm -RuleName $(Format-SamCode ($n.Name)) -QueryExpression $(Format-SamCode (Get-SamInstalledQuery $P.ProductPattern))") }
        if ($n.Kind -eq 'Not Installed') {
            $lines.Add("Add-CMDeviceCollectionIncludeMembershipRule -CollectionName $nm -IncludeCollectionName $(Format-SamCode $ev)")
            $lines.Add("Add-CMDeviceCollectionExcludeMembershipRule -CollectionName $nm -ExcludeCollectionName $(Format-SamCode ("$(([string]$P.Prefix).Trim()) Installed"))")
        }
        if (([string]$P.Folder).Trim()) { $lines.Add("Move-CMObject -InputObject (Get-CMDeviceCollection -Name $nm) -FolderPath $(Format-SamCode ("$($site):\DeviceCollection\$(([string]$P.Folder).Trim('\ '))"))") }
    }
    return @($lines.ToArray())
}

# Creates the plan's missing collections (Installed first). $false = one failed (stop).
function Invoke-SamCollectionCreates {
    param($Plan)
    $P = $Plan
    $S = $global:SAM
    $site = [string]$S.Settings.SiteCode
    $ev = ([string]$P.Everyone).Trim()
    $prefix = ([string]$P.Prefix).Trim()
    $useFolder = [bool](([string]$P.Folder).Trim())
    if ($useFolder -and @(Get-SamProductionCreates $P).Count) {
        foreach ($mf in @(Get-SamMissingFolders $P.Folder)) {
            try { New-SamCmFolder -Parent $mf.Parent -Name $mf.Name; Write-SamLog "  Created folder $($mf.Path)" -Level Success; $S.Cache.DeviceFolderPaths = @($S.Cache.DeviceFolderPaths) + $mf.Path }
            catch { Write-SamLog "  Could not create folder '$($mf.Path)': $($_.Exception.Message) - the collections stay in the root" -Level Warning; $useFolder = $false; break }
        }
    }
    foreach ($n in @(Get-SamProductionCreates $P)) {
        try {
            Invoke-SamCM {
                if ($n.Kind -eq 'Available') { $null = New-CMDeviceCollection -Name $n.Name -LimitingCollectionName $ev -RefreshType Manual -ErrorAction Stop }
                else {
                    $daily = New-CMSchedule -RecurInterval Days -RecurCount 1
                    $null = New-CMDeviceCollection -Name $n.Name -LimitingCollectionName $ev -RefreshType Periodic -RefreshSchedule $daily -ErrorAction Stop
                }
                if ($n.Kind -eq 'Installed') { $null = Add-CMDeviceCollectionQueryMembershipRule -CollectionName $n.Name -RuleName $n.Name -QueryExpression (Get-SamInstalledQuery $P.ProductPattern) -ErrorAction Stop }
                if ($n.Kind -eq 'Not Installed') {
                    $null = Add-CMDeviceCollectionIncludeMembershipRule -CollectionName $n.Name -IncludeCollectionName $ev -ErrorAction Stop
                    $null = Add-CMDeviceCollectionExcludeMembershipRule -CollectionName $n.Name -ExcludeCollectionName "$prefix Installed" -ErrorAction Stop
                }
            }
            Write-SamLog "  Created collection '$($n.Name)'" -Level Success
            try { $S.App.LogAction("Created collection '$($n.Name)': $($n.What)") } catch { }
        }
        catch { Write-SamLog "  Could not create '$($n.Name)': $($_.Exception.Message)" -Level Error; return $false }
        if ($useFolder) {
            try { Invoke-SamCM { Move-CMObject -InputObject (Get-CMDeviceCollection -Name $n.Name -ErrorAction Stop) -FolderPath "$($site):\DeviceCollection\$(([string]$P.Folder).Trim('\ '))" -ErrorAction Stop } }
            catch { Write-SamLog "  '$($n.Name)' left in the root: $($_.Exception.Message)" -Level Warning }
        }
    }
    return $true
}

function Get-SamProductionCommandText {
    param($Plan)
    $P = $Plan
    $site = [string]$global:SAM.Settings.SiteCode
    $ev = ([string]$P.Everyone).Trim()
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in @(Get-SamCollectionCreateLines $P)) { $lines.Add($l) }
    foreach ($o in @(Get-SamProductionOpts $P)) {
        $t = Get-SamDeployCommandText -AppNames @($P.AppName) -Opt $o
        foreach ($l in ($t -split "`r`n")) { if ($l -notmatch '^(Import-Module|Set-Location|# ConfigMgr console)') { $lines.Add($l) } }
    }
    $rm = @($P.Removes | Where-Object { $_.Remove })
    if ($P.IsAdmin -and $rm.Count) {
        $lines.Add('# ---- older versions: production deployments deleted')
        foreach ($d in $rm) { $lines.Add('Remove-CMApplicationDeployment -Name ' + (Format-SamCode $d.Application) + ' -CollectionName ' + (Format-SamCode $d.Collection) + ' -Force') }
    }
    return (Get-SamCmCode -Lines $lines -Note "Deploy to production: $($P.AppName)")
}

function Invoke-SamProductionPlan {
    param($Plan)
    $P = $Plan
    $S = $global:SAM
    $site = [string]$S.Settings.SiteCode
    $ev = ([string]$P.Everyone).Trim()
    $prefix = ([string]$P.Prefix).Trim()
    if (-not (Invoke-SamCollectionCreates $P)) { return $false }
    $ok = 0; $opts = @(Get-SamProductionOpts $P)
    foreach ($o in $opts) {
        Write-SamLog "[$($P.AppName)] $($o.Purpose) -> $($o.CollectionName)"
        if (@(Invoke-SamDeployApp -AppName $P.AppName -Opt $o) -contains $true) { $ok++ }
    }
    Write-SamLog "Deployments created: $ok of $($opts.Count)" -Level $(if ($ok -eq $opts.Count) { 'Success' } else { 'Warning' })
    if ($ok -ne $opts.Count) { Write-SamLog '  Older deployments were NOT deleted because a new deployment failed.' -Level Warning; return $false }
    if ($P.IsAdmin) {
        foreach ($d in @($P.Removes | Where-Object { $_.Remove })) {
            try {
                $a = Get-SamSmsData ('SELECT * FROM SMS_ApplicationAssignment WHERE AssignmentID = {0}' -f [int]$d.AssignmentID) | Select-Object -First 1
                if ($a) { Remove-CimInstance -InputObject $a -ErrorAction Stop }
                else { Invoke-SamCM { Remove-CMApplicationDeployment -Name $d.Application -CollectionName $d.Collection -Force -ErrorAction Stop } }
                Write-SamLog "  Deleted: $($d.Application) -> $($d.Collection)" -Level Success
                try { $S.App.LogAction("Deleted deployment '$($d.Application)' -> '$($d.Collection)' (replaced by $($P.AppName))") } catch { }
            }
            catch { Write-SamLog "  Could not delete $($d.Application) -> $($d.Collection): $($_.Exception.Message)" -Level Warning }
        }
    }
    return $true
}

# ---------------- the window ----------------

function Invoke-SamDeployToProduction {
    param([string]$AppName)
    $S = $global:SAM
    $app = $S.Cache.AppsByName[$AppName]
    if (-not $app) { Write-SamLog "Not found in the cache: $AppName - Refresh first." -Level Warning; return }
    Write-SamLog "[$AppName] Deploy to production"
    $name = Get-SamAppDetectionName -AppName $AppName
    $plan = New-SamProductionPlan -App $app -DisplayName $name
    $ui = New-SamProductionDialog -Plan $plan
    try { $go = ($ui.Form.ShowDialog((Get-SamOwnerForm)) -eq [System.Windows.Forms.DialogResult]::OK) }
    finally { $ui.Form.Dispose() }
    if (-not $go) { Write-SamLog '  Cancelled.'; return }
    $lines = @($plan.Rows | Where-Object { $_.Use } | ForEach-Object { "$($_.Purpose) -> $($_.Collection)" + $(if ($_.Status -eq 'will be created') { '  (new collection)' } else { '' }) })
    $rm = @($plan.Removes | Where-Object { $_.Remove })
    if ($plan.IsAdmin -and $rm.Count) { $lines += @($rm | ForEach-Object { "delete: $($_.Application) -> $($_.Collection)" }) }
    if (-not (Confirm-SamBatch 'Deploy to production' "Deploy $AppName to production?" $lines -Code (Get-SamProductionCommandText -Plan $plan))) { Write-SamLog '  Cancelled.'; return }
    [void](Invoke-SamProductionPlan -Plan $plan)
    Invoke-SamAfterSccmChange
}

function New-SamProductionDialog {
    param($Plan)
    $S = $global:SAM
    $st = @{ Plan = $Plan; Loading = $false }
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Deploy to production - $($Plan.AppName)"
    $dlg.Size = New-Object System.Drawing.Size(1080, 800)
    $dlg.MinimumSize = New-Object System.Drawing.Size(900, 640)
    $dlg.StartPosition = 'CenterParent'; $dlg.MinimizeBox = $false; $dlg.ShowInTaskbar = $false
    $st.Form = $dlg

    $head = New-Object System.Windows.Forms.Label
    $head.Dock = 'Top'; $head.Height = 30; $head.Padding = New-Object System.Windows.Forms.Padding(10, 7, 10, 0)
    $head.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $head.Text = $(if ($Plan.Mode -eq 'Previous') { "$($Plan.AppName)  -  the same deployments as $($Plan.Previous)" } else { "$($Plan.AppName)  -  new software (no earlier version in production)" })

    # ---- options: new software + new collections
    $opt = New-Object System.Windows.Forms.Panel
    $opt.Dock = 'Top'; $opt.Height = 118
    $lbl = { param($t, $x, $y) $l = New-Object System.Windows.Forms.Label; $l.Text = $t; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point($x, ($y + 3)); $opt.Controls.Add($l); $l }
    $rbAll = New-Object System.Windows.Forms.RadioButton
    $rbAll.Text = 'Available to all'; $rbAll.AutoSize = $true; $rbAll.Location = New-Object System.Drawing.Point(12, 6)
    $rbLic = New-Object System.Windows.Forms.RadioButton
    $rbLic.Text = 'Licensed (only devices I add)'; $rbLic.AutoSize = $true; $rbLic.Location = New-Object System.Drawing.Point(150, 6)
    $rbAll.Checked = ($Plan.Access -eq 'All'); $rbLic.Checked = -not $rbAll.Checked
    $rbAll.Enabled = ($Plan.Mode -eq 'New'); $rbLic.Enabled = $rbAll.Enabled
    $opt.Controls.AddRange(@($rbAll, $rbLic))
    [void](& $lbl $(if ($Plan.Mode -eq 'New') { '(new software: choose who may install it)' } else { '(kept from the previous version)' }) 380 6)
    [void](& $lbl 'Collection name prefix:' 12 36)
    $txtPrefix = New-Object System.Windows.Forms.TextBox; $txtPrefix.Location = New-Object System.Drawing.Point(200, 36); $txtPrefix.Width = 230; $txtPrefix.Text = $Plan.Prefix
    [void](& $lbl 'Installed software like:' 450 36)
    $txtPat = New-Object System.Windows.Forms.TextBox; $txtPat.Location = New-Object System.Drawing.Point(610, 36); $txtPat.Width = 250; $txtPat.Text = $Plan.ProductPattern
    [void](& $lbl 'Available to all = members of:' 12 66)
    $cboEv = New-Object System.Windows.Forms.ComboBox
    $cboEv.Location = New-Object System.Drawing.Point(200, 66); $cboEv.Width = 330
    $cboEv.DropDownStyle = 'DropDown'; $cboEv.AutoCompleteMode = 'SuggestAppend'; $cboEv.AutoCompleteSource = 'ListItems'
    $cboEv.MaxDropDownItems = 25
    foreach ($c in @($S.Cache.Collections | Where-Object { $_.Type -eq 'Device' } | Sort-Object Name)) { [void]$cboEv.Items.Add($c.Name) }
    $cboEv.Text = [string]$Plan.Everyone
    [void](& $lbl 'Folder for new collections:' 550 66)
    $txtFolder = New-SamFolderCombo -X 720 -Y 66 -Text $Plan.Folder
    [void](& $lbl 'Required deadline: days after now' 12 94)
    $numDays = New-Object System.Windows.Forms.NumericUpDown
    $numDays.Location = New-Object System.Drawing.Point(250, 92); $numDays.Width = 60; $numDays.Minimum = 0; $numDays.Maximum = 90; $numDays.Value = [decimal][math]::Max(0, [math]::Min(90, [int]$Plan.DeadlineDays))
    $lblDead = & $lbl '' 320 94
    $opt.Controls.AddRange(@($txtPrefix, $txtPat, $cboEv, $txtFolder, $numDays))
    $st.Prefix = $txtPrefix; $st.Pattern = $txtPat; $st.Everyone = $cboEv; $st.Folder = $txtFolder; $st.Days = $numDays; $st.DeadLabel = $lblDead; $st.All = $rbAll

    # ---- deployments (top) / older deployments to delete (bottom)
    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = 'Fill'; $split.Orientation = 'Horizontal'; $split.SplitterDistance = 230
    $l1 = New-Object System.Windows.Forms.Label; $l1.Dock = 'Top'; $l1.Height = 22; $l1.Padding = New-Object System.Windows.Forms.Padding(6, 4, 0, 0)
    $l1.Text = 'New deployments of this version (the collections are not changed - only which version is deployed to them):'
    $gD = New-SamCheckGrid -Columns @(
        @{ Name = 'Use'; Header = 'Deploy'; Check = $true; Width = 55 },
        @{ Name = 'Purpose'; Header = 'Purpose'; Width = 80 },
        @{ Name = 'Collection'; Header = 'Collection'; Fill = 45 },
        @{ Name = 'Status'; Header = 'Status'; Width = 170 },
        @{ Name = 'Source'; Header = 'From'; Fill = 40 })
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel; $bar.Dock = 'Bottom'; $bar.Height = 38
    $btnPick = New-SamButton 'Change collection' 150
    $bar.Controls.Add($btnPick)
    $split.Panel1.Controls.Add($gD); $split.Panel1.Controls.Add($l1); $split.Panel1.Controls.Add($bar)
    $l2 = New-Object System.Windows.Forms.Label; $l2.Dock = 'Top'; $l2.Height = 22; $l2.Padding = New-Object System.Windows.Forms.Padding(6, 4, 0, 0)
    $l2.Text = $(if ($Plan.IsAdmin) { 'Older versions: production deployments deleted after the new ones are made (test deployments are kept):' } else { 'Older versions: production deployments (deleting them needs the admin password):' })
    $gR = New-SamCheckGrid -Columns @(
        @{ Name = 'Remove'; Header = 'Delete'; Check = $true; Width = 55 },
        @{ Name = 'Application'; Header = 'Application'; Fill = 45 },
        @{ Name = 'Collection'; Header = 'Collection'; Fill = 45 },
        @{ Name = 'Purpose'; Header = 'Purpose'; Width = 90 })
    if (-not $Plan.IsAdmin) { $gR.ReadOnly = $true }
    $split.Panel2.Controls.Add($gR); $split.Panel2.Controls.Add($l2)
    $st.Grid = $gD; $st.RemoveGrid = $gR

    $checks = New-Object System.Windows.Forms.RichTextBox
    $checks.Dock = 'Bottom'; $checks.Height = 90; $checks.ReadOnly = $true; $checks.BorderStyle = 'FixedSingle'
    $st.ChecksBox = $checks
    $foot = New-Object System.Windows.Forms.FlowLayoutPanel; $foot.Dock = 'Bottom'; $foot.Height = 44
    $btnGo = New-SamButton 'Deploy' 120 $global:SamClrGood
    $btnCancel = New-SamButton 'Cancel' 100; $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $foot.Controls.AddRange(@($btnGo, $btnCancel)); $dlg.CancelButton = $btnCancel

    $dlg.Controls.Add($split); $dlg.Controls.Add($opt); $dlg.Controls.Add($head); $dlg.Controls.Add($checks); $dlg.Controls.Add($foot)

    $st.Load = {
        $P = $st.Plan
        $st.Loading = $true
        try {
            $g = $st.Grid; $g.Rows.Clear()
            foreach ($r in @($P.Rows)) {
                $ix = $g.Rows.Add(@([bool]$r.Use, $r.Purpose, $r.Collection, $r.Status, $r.Source))
                $g.Rows[$ix].DefaultCellStyle.BackColor = switch -Wildcard ($r.Status) { 'exists' { [System.Drawing.Color]::Empty } 'will be created' { $global:SamClrInfo } 'already deployed' { [System.Drawing.Color]::Gainsboro } default { $global:SamClrBad } }
            }
            $rg = $st.RemoveGrid; $rg.Rows.Clear()
            foreach ($d in @($P.Removes)) { [void]$rg.Rows.Add(@([bool]($d.Remove -and $P.IsAdmin), $d.Application, $d.Collection, $d.Purpose)) }
            $st.DeadLabel.Text = 'deadline ' + (Get-Date).AddDays([int]$P.DeadlineDays).ToString('ddd yyyy-MM-dd HH:mm') + ' (client local time)'
        }
        finally { $st.Loading = $false }
    }.GetNewClosure()
    $st.Collect = {
        $P = $st.Plan
        $P.Prefix = $st.Prefix.Text.Trim(); $P.ProductPattern = $st.Pattern.Text.Trim()
        $P.Everyone = $st.Everyone.Text.Trim(); $P.Folder = $st.Folder.Text.Trim(); $P.DeadlineDays = [int]$st.Days.Value
    }.GetNewClosure()
    $st.Refresh = {
        & $st.Collect
        Update-SamProductionStatus $st.Plan
        & $st.Load
        $rtb = $st.ChecksBox; $rtb.Clear()
        $list = @(Get-SamProductionChecks -Plan $st.Plan)
        foreach ($c in $list) {
            $rtb.SelectionStart = $rtb.TextLength
            $rtb.SelectionColor = switch ($c.Level) { 'Error' { [System.Drawing.Color]::Firebrick } 'Warning' { [System.Drawing.Color]::DarkOrange } default { [System.Drawing.Color]::DimGray } }
            $rtb.AppendText($(switch ($c.Level) { 'Error' { 'MUST FIX: ' } 'Warning' { 'Check: ' } default { 'Note: ' } }) + $c.Text + "`r`n")
        }
        return @($list | Where-Object { $_.Level -eq 'Error' }).Count
    }.GetNewClosure()
    $st.SetAccess = {
        param([string]$Access)
        & $st.Collect
        $st.Plan.Access = $Access
        Set-SamProductionNewRows $st.Plan
        [void](& $st.Refresh)
    }.GetNewClosure()
    $st.TryDeploy = { return ((& $st.Refresh) -eq 0) }.GetNewClosure()

    $rbAll.Add_CheckedChanged({ if (-not $st.Loading -and $st.All.Checked) { Invoke-SamSafe 'Access' { & $st.SetAccess 'All' } } }.GetNewClosure())
    $rbLic.Add_CheckedChanged({ if (-not $st.Loading -and -not $st.All.Checked) { Invoke-SamSafe 'Access' { & $st.SetAccess 'Licensed' } } }.GetNewClosure())
    foreach ($ctl in @($txtPrefix, $txtPat, $txtFolder)) { $ctl.Add_Leave({ Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) } }.GetNewClosure()) }
    $cboEv.Add_Leave({ Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) } }.GetNewClosure())
    $cboEv.Add_SelectedIndexChanged({ if (-not $st.Loading) { Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) } } }.GetNewClosure())
    $numDays.Add_ValueChanged({ if (-not $st.Loading) { Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) } } }.GetNewClosure())
    $gD.Add_CellValueChanged({
        param($s, $e)
        if ($st.Loading -or $e.RowIndex -lt 0 -or $e.ColumnIndex -ne 0) { return }
        @($st.Plan.Rows)[$e.RowIndex].Use = [bool]$s.Rows[$e.RowIndex].Cells[0].Value
        Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) }
    }.GetNewClosure())
    $gR.Add_CellValueChanged({
        param($s, $e)
        if ($st.Loading -or $e.RowIndex -lt 0 -or $e.ColumnIndex -ne 0) { return }
        @($st.Plan.Removes)[$e.RowIndex].Remove = [bool]$s.Rows[$e.RowIndex].Cells[0].Value
        Invoke-SamSafe 'Refresh' { [void](& $st.Refresh) }
    }.GetNewClosure())
    $btnPick.Add_Click({
        Invoke-SamSafe 'Change collection' {
            $cell = $st.Grid.CurrentCell
            if (-not $cell) { return }
            $row = @($st.Plan.Rows)[$cell.RowIndex]
            $items = @($global:SAM.Cache.Collections | Where-Object { $_.Type -eq 'Device' })
            $pick = Show-SamListPicker -Title 'Pick the collection' -Prompt "$($row.Purpose) deployment" -OkText 'Use it' -Items $items -PreselectProperty 'Name' -PreselectValue $row.Collection -Columns @(
                @{ Name = 'Name'; Header = 'Collection'; Fill = 60 }, @{ Name = 'Members'; Header = 'Members'; Width = 80 }, @{ Name = 'Folder'; Header = 'Folder'; Fill = 30 })
            if (-not $pick) { return }
            $row.Collection = @($pick)[0].Name; $row.Auto = $false; $row.Use = $true; $row.Source = 'picked'
            [void](& $st.Refresh)
        }
    }.GetNewClosure())
    $btnGo.Add_Click({
        Invoke-SamSafe 'Deploy' {
            if (& $st.TryDeploy) { $st.Form.DialogResult = [System.Windows.Forms.DialogResult]::OK }
            else { [System.Media.SystemSounds]::Beep.Play() }
        }
    }.GetNewClosure())

    [void](& $st.Refresh)
    return @{ Form = $dlg; State = $st }
}
