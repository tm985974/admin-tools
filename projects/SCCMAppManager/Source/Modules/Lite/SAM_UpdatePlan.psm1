# SAM_UpdatePlan.psm1   (LITE TIER)
#
# "Create Application Update": the logic without the window (SAM_UpdateWizard
# shows it). Works for any application whose one deployment type is a Script
# deployment type with a script detection method.
#
#   Get-SamAppForUpdate   -> reads the application from SCCM (Export-SamAppToJson
#                            config + what Phase 1 cannot copy, the icon)
#   New-SamUpdatePlan     -> pick the new installer: version from the file, the old
#                            installer / launcher script found, every proposal made
#   Update-SamPlanProposals -> re-makes the proposals after the version is changed
#   Invoke-SamUpdatePlan  -> copies the files (old installer left out), adds the new
#                            installer, edits the references, creates the application
#
# A "kind" is one replacement: the old installer file name -> the new one, an old
# version -> the new one, the old MSI ProductCode -> the new one. Supporting files
# get one row per line and kind (a "hit"), each with its own tick.

$global:SamTextExtensions      = @('.ps1', '.psm1', '.psd1', '.cmd', '.bat', '.vbs', '.js', '.wsf', '.ini', '.xml', '.txt', '.json', '.cfg', '.config', '.inf', '.iss', '.reg')
$global:SamScriptExtensions    = @('.ps1', '.cmd', '.bat', '.vbs', '.js', '.wsf')
$global:SamInstallerExtensions = @('.msi', '.exe', '.msp', '.msix', '.msixbundle', '.appx', '.appxbundle')
$global:SamDefaultExitCodes    = @('0', '1707', '3010', '1641', '1618')

# ---------------- reading files ----------------

# Every property of an MSI's Property table (ProductCode, ProductVersion, ProductName,
# Manufacturer ...). Releases the COM objects so the .msi is not left locked.
function Get-SamMsiProperties {
    param([string]$MsiPath)
    $h = @{}
    if (-not $MsiPath -or -not [IO.File]::Exists($MsiPath)) { return $h }
    $wi = $null; $db = $null; $view = $null
    try {
        $wi   = New-Object -ComObject WindowsInstaller.Installer
        $db   = $wi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $wi, @($MsiPath, 0))
        $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @('SELECT Property, Value FROM Property'))
        [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
        while ($true) {
            $rec = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
            if (-not $rec) { break }
            $k = [string]$rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1)
            $v = [string]$rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 2)
            $h[$k] = $v.Trim()
            try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($rec) } catch { }
        }
    }
    catch { Write-SamLog "  Could not read the MSI properties of $MsiPath : $($_.Exception.Message)" -Level Warning }
    finally {
        if ($view) { try { [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null) } catch { } }
        foreach ($o in @($view, $db, $wi)) {
            if ($o) { try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($o) } catch { } }
        }
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    }
    return $h
}

# The first dotted version in a text ("Setup_8.7.1_x64.exe" -> 8.7.1), or ''.
# Takes the LAST one in a file name, which is usually the version, not "x64" etc.
function Get-SamVersionFromText {
    param([string]$Text, [switch]$Last)
    $all = [regex]::Matches([string]$Text, '(?<![\d.])\d+(?:\.\d+)+(?![\d.]*\d)')
    if ($all.Count -eq 0) { return '' }
    if ($Last) { return $all[$all.Count - 1].Value }
    return $all[0].Value
}

# Ways to read a version from an installer. The registry DisplayVersion that detection
# checks is whatever the installer writes: an MSI writes its ProductVersion; an EXE
# installer often its file version without the trailing .0 (Notepad++: file 8.9.9.0,
# product "8.99", registry 8.9.9). The rule that gave the PREVIOUS version's values
# (its installer is in the current content folder) is used for the new one.
$global:SamVersionRules = [ordered]@{
    MSI      = 'MSI ProductVersion'
    FileTrim = 'file version, trailing .0 dropped'
    File3    = 'file version, 3 parts'
    File     = 'file version'
    Product  = 'product version'
    File2    = 'file version, 2 parts'
    FileName = 'file name'
}

function Get-SamVersionByRule {
    param($Info, [string]$Rule)
    if (-not $Info) { return '' }
    $fv = [string]$Info.FileVersion
    $parts = @($fv.Split('.') | Where-Object { $_ -ne '' })
    switch ($Rule) {
        'MSI'      { if ($Info.Extension -eq '.msi') { return [string]$Info.ProductVersion }; return '' }
        'Product'  { if ($Info.Extension -ne '.msi') { return [string]$Info.ProductVersion }; return '' }
        'File'     { return $fv }
        'FileTrim' {
            if (-not $parts.Count) { return '' }
            while ($parts.Count -gt 2 -and $parts[$parts.Count - 1] -eq '0') { $parts = @($parts[0..($parts.Count - 2)]) }
            return ($parts -join '.')
        }
        'File3'    { if ($parts.Count -ge 3) { return ($parts[0..2] -join '.') }; return '' }
        'File2'    { if ($parts.Count -ge 2) { return ($parts[0..1] -join '.') }; return '' }
        'FileName' { return (Get-SamVersionFromText ([IO.Path]::GetFileNameWithoutExtension([string]$Info.Name)) -Last) }
    }
    return ''
}

# Every different version the file offers: @{ Rule; Label; Value }.
function Get-SamVersionCandidates {
    param($Info)
    $seen = @{}
    foreach ($r in @($global:SamVersionRules.Keys)) {
        $v = Get-SamVersionByRule $Info $r
        if ($v -and -not $seen.ContainsKey($v)) { $seen[$v] = $true; [pscustomobject]@{ Rule = $r; Label = $global:SamVersionRules[$r]; Value = $v } }
    }
}

# The rule that turns $Info into $Target ('' = none matches).
function Find-SamVersionRule {
    param($Info, [string]$Target)
    if (-not $Info -or -not $Target) { return '' }
    foreach ($r in @($global:SamVersionRules.Keys)) { if ((Get-SamVersionByRule $Info $r) -eq $Target) { return $r } }
    return ''
}

# Without a previous version to learn from: MSI ProductVersion, else the file version
# without trailing .0, else the product version, else the file name.
function Get-SamDefaultVersionRule {
    param($Info)
    foreach ($r in @('MSI', 'FileTrim', 'Product', 'FileName')) { if (Get-SamVersionByRule $Info $r) { return $r } }
    return ''
}

# The new installer: type, version (and where it came from), MSI ProductCode.
function Get-SamInstallerFileInfo {
    param([string]$Path)
    $ext = [IO.Path]::GetExtension($Path).ToLower()
    $o = [pscustomobject]@{
        Name = [IO.Path]::GetFileName($Path); FullPath = $Path; Extension = $ext
        Type = $ext.TrimStart('.').ToUpper(); Version = ''; VersionSource = ''
        FileVersion = ''; ProductVersion = ''; ProductCode = ''; ProductName = ''; Publisher = ''
    }
    if ($ext -eq '.msi') {
        $p = Get-SamMsiProperties $Path
        $o.ProductCode = [string]$p['ProductCode']; $o.ProductVersion = [string]$p['ProductVersion']
        $o.ProductName = [string]$p['ProductName']; $o.Publisher = [string]$p['Manufacturer']
        if ($o.ProductVersion) { $o.Version = $o.ProductVersion; $o.VersionSource = 'MSI ProductVersion' }
    }
    elseif (@('.exe', '.msp', '.dll') -contains $ext) {
        try {
            $vi = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
            $o.ProductVersion = Get-SamVersionFromText ([string]$vi.ProductVersion)
            # The numeric parts (the text can be "8, 9, 9, 0" in old files)
            if ($vi.FileMajorPart -or $vi.FileMinorPart -or $vi.FileBuildPart -or $vi.FilePrivatePart) {
                $o.FileVersion = '{0}.{1}.{2}.{3}' -f $vi.FileMajorPart, $vi.FileMinorPart, $vi.FileBuildPart, $vi.FilePrivatePart
            }
            else { $o.FileVersion = Get-SamVersionFromText ([string]$vi.FileVersion) }
            $o.ProductName = ([string]$vi.ProductName).Trim(); $o.Publisher = ([string]$vi.CompanyName).Trim()
        }
        catch { }
    }
    $rule = Get-SamDefaultVersionRule $o
    if ($rule) { $o.Version = Get-SamVersionByRule $o $rule; $o.VersionSource = $global:SamVersionRules[$rule] }
    return $o
}

# A text file with its encoding, so an edit writes it back the same way
# (BOM or not, UTF-8 / UTF-16 / ANSI).
function Read-SamTextFile {
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $enc = $null; $skip = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = New-Object Text.UTF8Encoding($true); $skip = 3 }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = New-Object Text.UnicodeEncoding($false, $true); $skip = 2 }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $enc = New-Object Text.UnicodeEncoding($true, $true); $skip = 2 }
    if ($enc) { return [pscustomobject]@{ Text = $enc.GetString($bytes, $skip, $bytes.Length - $skip); Encoding = $enc } }
    try {
        $strict = New-Object Text.UTF8Encoding($false, $true)
        return [pscustomobject]@{ Text = $strict.GetString($bytes); Encoding = (New-Object Text.UTF8Encoding($false)) }
    }
    catch { return [pscustomobject]@{ Text = [Text.Encoding]::Default.GetString($bytes); Encoding = [Text.Encoding]::Default } }
}

function Write-SamTextFile {
    param([string]$Path, [string]$Text, $Encoding)
    [IO.File]::WriteAllText($Path, $Text, $Encoding)
}

# Every file under a folder as paths relative to it ("Files\setup.ini").
function Get-SamRelativeFiles {
    param([string]$Folder)
    $root = $Folder.TrimEnd('\') + '\'
    $out = New-Object System.Collections.ArrayList
    foreach ($f in [IO.Directory]::GetFiles($Folder, '*', [IO.SearchOption]::AllDirectories)) {
        [void]$out.Add($f.Substring($root.Length))
    }
    return @($out.ToArray() | Sort-Object)
}

# ---------------- the detection script ----------------

# The value of the standard detection script's  $displayversion = "x.y.z"  line, or ''.
function Get-SamDetectionVersion {
    param([string]$ScriptText)
    $m = [regex]::Match([string]$ScriptText, '(?im)^\s*\$displayversion\s*=\s*["'']([^"'']*)["'']')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

function Set-SamDetectionVersion {
    param([string]$ScriptText, [string]$Version)
    return [regex]::Replace([string]$ScriptText, '(?im)^(\s*\$displayversion\s*=\s*["''])([^"'']*)(["''])',
        { param($m) $m.Groups[1].Value + $Version + $m.Groups[3].Value })
}

# "This version or newer": the standard script's exact  $dv -eq $displayversion  becomes a
# [version] comparison (a version that is not a plain number falls back to the exact match).
# Newer versions (a browser that updated itself) then count as installed - no downgrade.
function Test-SamDetectionOrNewer {
    param([string]$ScriptText)
    return ([string]$ScriptText -match '\[version\]\s*\$dv\s*-ge\s*\[version\]\s*\$displayversion')
}
function Test-SamDetectionCanOrNewer {
    param([string]$ScriptText)
    return ((Test-SamDetectionOrNewer $ScriptText) -or ([string]$ScriptText -match '\$dv\s+-eq\s+\$displayversion'))
}
function Set-SamDetectionOrNewer {
    param([string]$ScriptText)
    $t = [string]$ScriptText
    if (Test-SamDetectionOrNewer $t) { return $t }
    $t = [regex]::Replace($t, '\$dv\s+-eq\s+\$displayversion',
        { param($m) '$(try { [version]$dv -ge [version]$displayversion } catch { $dv -eq $displayversion })' })
    $t = [regex]::Replace($t, '(?im)^(\s*\$displayversion\s*=[^#\r\n]*)#\s*exact match',
        { param($m) $m.Groups[1].Value + '# this version or newer' })
    return $t
}

# The detection script for the plan's detection version (and the "or newer" choice).
function Get-SamProposedDetection {
    param($Plan)
    if (-not $Plan.DetectIsTemplate) { return (Edit-SamTextAllKinds $Plan.OldDetection (Get-SamReplaceKinds -Plan $Plan -Target 'Detection')) }
    $d = Set-SamDetectionVersion $Plan.OldDetection $Plan.DetectVersion
    if ($Plan.OrNewer) { $d = Set-SamDetectionOrNewer $d }
    return $d
}

# ---------------- replacements ----------------

# The replacements for a plan, in the order they are applied: ProductCode, file name, versions.
# -Target 'Detection' maps the old versions to the detection version instead.
function Get-SamReplaceKinds {
    param($Plan, [ValidateSet('Files', 'Commands', 'Detection')] [string]$Target = 'Files')
    $kinds = New-Object System.Collections.ArrayList
    if ($Plan.OldCode -and $Plan.NewCode -and $Plan.OldCode -ne $Plan.NewCode) {
        [void]$kinds.Add([pscustomobject]@{ Kind = 'ProductCode'; Find = $Plan.OldCode; With = $Plan.NewCode; Mode = 'Literal' })
    }
    if ($Plan.OldInstallerName -and $Plan.Installer -and $Plan.OldInstallerName -ne $Plan.Installer.Name) {
        [void]$kinds.Add([pscustomobject]@{ Kind = 'File name'; Find = $Plan.OldInstallerName; With = $Plan.Installer.Name; Mode = 'Literal' })
    }
    $newV = if ($Target -eq 'Detection') { [string]$Plan.DetectVersion } else { [string]$Plan.NewVersion }
    if ($newV) {
        foreach ($v in @($Plan.OldVersions)) {
            if ($v -and $v -ne $newV) { [void]$kinds.Add([pscustomobject]@{ Kind = 'Version'; Find = $v; With = $newV; Mode = 'Version' }) }
        }
    }
    return @($kinds.ToArray())
}

function Invoke-SamReplaceKind {
    param([string]$Text, $Kind)
    if ($Kind.Mode -eq 'Version') { return (Edit-SamTextVersion $Text $Kind.Find $Kind.With) }
    return (Edit-SamTextLiteral $Text $Kind.Find $Kind.With)
}

function Edit-SamTextAllKinds {
    param([string]$Text, $Kinds)
    $t = $Text
    foreach ($k in @($Kinds)) { if ($k) { $t = Invoke-SamReplaceKind $t $k } }
    return $t
}

# One row per changed line and kind in the ticked text files of the OLD folder.
# A ProductCode change inside a script is NOT ticked by default: a wrapper that
# removes the previous version with  msiexec /x {OLD-CODE}  must keep the old code.
function Get-SamReferenceHits {
    param([string]$Folder, $Files, $Kinds)
    $hits = New-Object System.Collections.ArrayList
    if (-not @($Kinds).Count) { return @() }
    foreach ($rel in @($Files)) {
        $ext = [IO.Path]::GetExtension($rel).ToLower()
        if ($global:SamTextExtensions -notcontains $ext) { continue }
        $path = [IO.Path]::Combine($Folder, $rel)
        try {
            if ((New-Object IO.FileInfo $path).Length -gt 5MB) { continue }
            $tf = Read-SamTextFile $path
        }
        catch { Write-SamLog "  Could not read $rel : $($_.Exception.Message)" -Level Warning; continue }
        $lines = $tf.Text -split "`n"
        for ($i = 0; $i -lt $lines.Count; $i++) {
            foreach ($k in @($Kinds)) {
                $new = Invoke-SamReplaceKind $lines[$i] $k
                if ($new -ceq $lines[$i]) { continue }
                $isScript = $global:SamScriptExtensions -contains $ext
                $apply = -not ($k.Kind -eq 'ProductCode' -and $isScript)
                [void]$hits.Add([pscustomobject]@{
                    Apply = $apply; File = $rel; Line = $i + 1; Kind = $k.Kind
                    Old = $lines[$i].TrimEnd("`r"); New = $new.TrimEnd("`r")
                    Note = $(if (-not $apply) { 'Script: an uninstall of the OLD version must keep the old code' } else { '' })
                    KindObj = $k
                })
            }
        }
    }
    return @($hits.ToArray())
}

# Writes the ticked hits into the copies in the NEW folder (the old folder is never touched).
# Returns the relative paths that were changed.
function Invoke-SamReferenceEdits {
    param([string]$Folder, $Hits)
    $changed = New-Object System.Collections.ArrayList
    $byFile = @{}
    foreach ($h in @($Hits)) {
        if (-not $h -or -not $h.Apply) { continue }
        if (-not $byFile.ContainsKey($h.File)) { $byFile[$h.File] = New-Object System.Collections.ArrayList }
        [void]$byFile[$h.File].Add($h)
    }
    foreach ($rel in @($byFile.Keys | Sort-Object)) {
        $path = [IO.Path]::Combine($Folder, $rel)
        if (-not [IO.File]::Exists($path)) { Write-SamLog "  Not in the new folder (not copied?): $rel" -Level Warning; continue }
        $tf = Read-SamTextFile $path
        $lines = $tf.Text -split "`n"
        $byLine = @{}
        foreach ($h in $byFile[$rel]) {
            $n = [int]$h.Line
            if (-not $byLine.ContainsKey($n)) { $byLine[$n] = New-Object System.Collections.ArrayList }
            [void]$byLine[$n].Add($h.KindObj)
        }
        foreach ($n in @($byLine.Keys)) {
            if ($n -lt 1 -or $n -gt $lines.Count) { continue }
            $lines[$n - 1] = Edit-SamTextAllKinds $lines[$n - 1] @($byLine[$n].ToArray())
        }
        Write-SamTextFile $path ($lines -join "`n") $tf.Encoding
        Write-SamLog "  Updated references in $rel ($($byFile[$rel].Count) change(s))" -Level Success
        [void]$changed.Add($rel)
    }
    return @($changed.ToArray())
}

# ---------------- finding the old installer ----------------

# What the deployment type runs (Launcher: a script named in the install command)
# and which file in the old folder is the installer the new file replaces.
function Find-SamOldInstaller {
    param([string]$Folder, $Files, [string]$InstallCommand, [string]$NewExtension, $OldVersions)
    $r = [pscustomobject]@{ Launcher = ''; OldInstaller = ''; Reason = '' }
    $files = @($Files)
    $cmd = [string]$InstallCommand
    $named = @($files | Where-Object { $cmd.IndexOf([IO.Path]::GetFileName($_), [StringComparison]::OrdinalIgnoreCase) -ge 0 } |
               Sort-Object { -([IO.Path]::GetFileName($_)).Length })
    $isInst = { param($f) $global:SamInstallerExtensions -contains [IO.Path]::GetExtension($f).ToLower() }
    $pick = {
        param($cands)
        $c = @($cands)
        if ($c.Count -le 1) { return @($c) }
        $same = @($c | Where-Object { [IO.Path]::GetExtension($_).ToLower() -eq $NewExtension })
        if ($same.Count -eq 1) { return $same }
        if ($same.Count) { $c = $same }
        foreach ($v in @($OldVersions)) {
            if (-not $v) { continue }
            $hv = @($c | Where-Object { [IO.Path]::GetFileName($_).Contains($v) })
            if ($hv.Count -eq 1) { return $hv }
        }
        return @()
    }

    $direct = @($named | Where-Object { & $isInst $_ })
    $launcher = @($named | Where-Object { $global:SamScriptExtensions -contains [IO.Path]::GetExtension($_).ToLower() }) | Select-Object -First 1
    if ($direct.Count) {
        $p = @(& $pick $direct)
        if ($p.Count) { $r.OldInstaller = $p[0]; $r.Reason = 'named in the install command'; return $r }
    }
    if ($launcher) {
        $r.Launcher = $launcher
        $text = ''
        try { $text = (Read-SamTextFile ([IO.Path]::Combine($Folder, $launcher))).Text } catch { }
        $inScript = @($files | Where-Object { (& $isInst $_) -and $text.IndexOf([IO.Path]::GetFileName($_), [StringComparison]::OrdinalIgnoreCase) -ge 0 })
        $p = @(& $pick $inScript)
        if ($p.Count) { $r.OldInstaller = $p[0]; $r.Reason = "called by $([IO.Path]::GetFileName($launcher))"; return $r }
    }
    # Not named anywhere (a script that finds its installer with a wildcard, *.msi):
    # the one file of the new installer's type, else the one with the old version in its name.
    $sameType = @($files | Where-Object { [IO.Path]::GetExtension($_).ToLower() -eq $NewExtension })
    if ($sameType.Count -eq 1) { $r.OldInstaller = $sameType[0]; $r.Reason = "the only $NewExtension file"; return $r }
    $p = @(& $pick @($files | Where-Object { & $isInst $_ }))
    if ($p.Count) { $r.OldInstaller = $p[0]; $r.Reason = 'has the old version in its name' }
    else { $r.Reason = 'not found - untick it on the Files page' }
    return $r
}

# ---------------- proposals ----------------

function Get-SamProposedContentPath {
    param([string]$OldPath, $OldVersions, [string]$NewVersion, [string]$RepositoryPath, [string]$BaseName)
    $p = ([string]$OldPath).TrimEnd('\')
    if (-not $p -or -not $NewVersion) { return '' }
    foreach ($v in @($OldVersions)) {
        if (-not $v) { continue }
        $q = Edit-SamTextVersion $p $v $NewVersion
        if ($q -ne $p) { return $q + '\' }
    }
    $leaf = [IO.Path]::GetFileName($p)
    if ($leaf -match $global:SamVersionFolderRegex) { return [IO.Path]::Combine([IO.Path]::GetDirectoryName($p), $NewVersion) + '\' }
    if ($RepositoryPath -and $BaseName) { return [IO.Path]::Combine($RepositoryPath.TrimEnd('\'), $BaseName, $NewVersion) + '\' }
    return "$p`_$NewVersion\"
}

function Get-SamProposedAppName {
    param([string]$OldName, $OldVersions, [string]$NewVersion, [string]$BaseName)
    foreach ($v in @($OldVersions)) {
        if (-not $v) { continue }
        $q = Edit-SamTextVersion $OldName $v $NewVersion
        if ($q -ne $OldName) { return $q }
    }
    $b = if ($BaseName) { $BaseName } else { $OldName }
    return ("$b $NewVersion").Trim()
}

# Re-makes everything that depends on the versions / the old installer. Values the
# user typed are overwritten (the window says so on the "Apply" button).
function Update-SamPlanProposals {
    param($Plan)
    $P = $Plan
    $cmdKinds = Get-SamReplaceKinds -Plan $P -Target 'Commands'
    $P.NewName = Get-SamProposedAppName -OldName $P.OldName -OldVersions $P.OldVersions -NewVersion $P.NewVersion -BaseName $P.BaseName
    $dtn = Get-SamProposedAppName -OldName $P.OldDtName -OldVersions $P.OldVersions -NewVersion $P.NewVersion -BaseName ''
    $P.NewDtName = $(if ($dtn -and $dtn -ne ("$($P.OldDtName) $($P.NewVersion)").Trim()) { $dtn } else { $P.NewName })
    $P.NewContent = Get-SamProposedContentPath -OldPath $P.OldContent -OldVersions $P.OldVersions -NewVersion $P.NewVersion -RepositoryPath $P.RepositoryPath -BaseName $P.BaseName
    $P.Install   = Edit-SamTextAllKinds $P.OldInstall $cmdKinds
    $P.Uninstall = Edit-SamTextAllKinds $P.OldUninstall $cmdKinds
    $P.Repair    = Edit-SamTextAllKinds $P.OldRepair $cmdKinds
    $P.Detection = Get-SamProposedDetection $P
    Update-SamPlanHits $P
}

function Update-SamPlanHits {
    param($Plan)
    $copy = @($Plan.Files | Where-Object { $_.Copy -and -not $_.IsNew } | ForEach-Object { $_.Rel })
    $Plan.Hits = @(Get-SamReferenceHits -Folder $Plan.OldContent -Files $copy -Kinds (Get-SamReplaceKinds -Plan $Plan -Target 'Files'))
}

# Problems and notes for the window. Blocking = Create is not allowed.
function Get-SamPlanChecks {
    param($Plan)
    $P = $Plan
    $out = New-Object System.Collections.ArrayList
    $add = { param($Level, $Text) [void]$out.Add([pscustomobject]@{ Level = $Level; Text = $Text }) }
    foreach ($b in @($P.Blockers)) { & $add 'Error' $b }
    if (-not $P.NewVersion) { & $add 'Error' 'Type the new version.' }
    elseif ($P.NewVersion -eq $P.OldVersion) { & $add 'Warning' "The new version is the same as the current one ($($P.OldVersion))." }
    if (-not ([string]$P.NewName).Trim()) { & $add 'Error' 'The application name is empty.' }
    elseif ($global:SAM -and $global:SAM.Cache -and $global:SAM.Cache.AppsByName -and $global:SAM.Cache.AppsByName.ContainsKey(([string]$P.NewName).Trim())) {
        & $add 'Error' "An application named '$($P.NewName)' already exists in SCCM."
    }
    $nc = ([string]$P.NewContent).Trim()
    if (-not $nc) { & $add 'Error' 'The new content folder is empty.' }
    elseif ($nc.TrimEnd('\') -ieq ([string]$P.OldContent).TrimEnd('\')) { & $add 'Error' 'The new content folder is the same as the current one.' }
    elseif ([IO.Directory]::Exists($nc) -and (Test-SamFolderHasFiles $nc)) { & $add 'Error' "The new content folder already has files: $nc" }
    if (-not $P.OldInstallerName) { & $add 'Warning' 'The old installer was not found. Untick it on the Files page so it is not copied.' }
    if ($P.Installer -and @($P.Files | Where-Object { $_.Copy -and -not $_.IsNew -and [IO.Path]::GetFileName($_.Rel) -ieq $P.Installer.Name }).Count) {
        & $add 'Warning' "A ticked file has the same name as the new installer ($($P.Installer.Name)); the new installer replaces it."
    }
    if ($P.DetectIsTemplate) {
        if (-not $P.DetectVersion) { & $add 'Error' 'Type the detection version (the DisplayVersion the installed program shows in the registry).' }
        elseif (([string]$P.DetectVersion).Split('.').Count -ge 4) { & $add 'Warning' "The detection version $($P.DetectVersion) has 4 parts. Programs often show 3 in the registry (Apps & features) - check one test PC." }
        if ($P.Installer -and $P.Installer.FileVersion -and $P.Installer.ProductVersion -and $P.Installer.FileVersion -ne $P.Installer.ProductVersion) {
            & $add 'Info' "The EXE has product version $($P.Installer.ProductVersion) and file version $($P.Installer.FileVersion); the product version was used."
        }
    }
    else { & $add 'Warning' 'The detection script is not the standard one ($displayversion line): check every version in it.' }
    if ($P.Detection -and $P.OldDetection -and (([string]$P.Detection) -replace '\r', '') -ceq (([string]$P.OldDetection) -replace '\r', '') -and $P.NewVersion -ne $P.OldVersion) { & $add 'Warning' 'The detection script is unchanged - the new version would be detected as the old one.' }
    foreach ($n in @($P.VersionNotes)) { & $add $n.Level $n.Text }
    foreach ($n in @($P.NotCopied)) { & $add 'Info' $n }
    return @($out.ToArray())
}

# ---------------- SCCM ----------------

# Everything about the application the update needs. Blockers = why Phase 1 cannot do it.
function Get-SamAppForUpdate {
    param([string]$AppName)
    $data = Invoke-SamCM {
        $a = Measure-SamStep '  Get-CMApplication' { Get-CMApplication -Name $AppName -ErrorAction Stop }
        $d = @(Measure-SamStep '  Get-CMDeploymentType' { Get-CMDeploymentType -ApplicationName $AppName -ErrorAction Stop })
        [pscustomobject]@{ App = $a; DTs = $d }
    }
    if (-not $data.App) { throw "Application not found: $AppName" }
    $dts = @($data.DTs | Where-Object { $_ })
    $blockers = New-Object System.Collections.ArrayList
    $notCopied = New-Object System.Collections.ArrayList
    if ($dts.Count -eq 0) { throw "$AppName has no deployment type." }
    if ($dts.Count -gt 1) { [void]$blockers.Add("$AppName has $($dts.Count) deployment types. This version updates applications with one (more come in a later version).") }
    $dt = $dts[0]
    if ([string]$dt.Technology -and [string]$dt.Technology -ne 'Script') { [void]$blockers.Add("The deployment type is '$($dt.Technology)'. This version updates Script deployment types only.") }

    $cfg = Export-SamAppToJson -AppName $AppName -AppObject $data.App -DtObject $dt
    if (-not $cfg) { throw "Could not read $AppName." }
    if (-not $cfg.DeploymentType.DetectionMethod.ScriptText) { [void]$blockers.Add('The detection method is not a script. This version updates applications with script detection only.') }
    if (-not $cfg.DeploymentType.ContentLocation) { [void]$blockers.Add('The deployment type has no content location.') }

    # What New-CMApplication / Add-CMScriptDeploymentType below do not copy (yet)
    try {
        $x = [xml]$dt.SDMPackageXML
        $d = $x.AppMgmtDigest.DeploymentType
        $req = @($d.Requirements.Rule | Where-Object { $_ }).Count
        if ($req) { [void]$notCopied.Add("Not copied: $req requirement(s) (OS, architecture ...). Add them to the new deployment type in the console.") }
        $dep = @($d.Dependencies.ChildNodes | Where-Object { $_ -and $_.LocalName -ne '#whitespace' }).Count
        if ($dep) { [void]$notCopied.Add("Not copied: $dep dependency group(s). Add them in the console.") }
        $codes = @($d.Installer.CustomData.ExitCodes.ExitCode | Where-Object { $_ } | ForEach-Object { [string]$_.GetAttribute('Code') })
        $extra = @($codes | Where-Object { $global:SamDefaultExitCodes -notcontains $_ })
        if ($extra.Count) { [void]$notCopied.Add("Not copied: custom return code(s) $($extra -join ', '). Add them in the console.") }
    }
    catch { Write-SamLog "  Could not read the deployment type details: $($_.Exception.Message)" -Level Warning }

    # The current icon, saved to a temp file for New-CMApplication
    $icon = ''
    try {
        $ax = [xml]$data.App.SDMPackageXML
        foreach ($ic in @($ax.GetElementsByTagName('Icon'))) {
            $dataNode = @($ic.ChildNodes | Where-Object { $_.LocalName -eq 'Data' }) | Select-Object -First 1
            if (-not $dataNode -or -not $dataNode.InnerText) { continue }
            $bytes = [Convert]::FromBase64String($dataNode.InnerText.Trim())
            $ext = if ($bytes.Length -ge 4 -and $bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50) { '.png' } elseif ($bytes.Length -ge 4 -and $bytes[0] -eq 0 -and $bytes[2] -eq 1) { '.ico' } else { '.png' }
            $icon = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('SamIcon_{0}{1}' -f [guid]::NewGuid().ToString('N'), $ext))
            [IO.File]::WriteAllBytes($icon, $bytes)
            break
        }
    }
    catch { $icon = ''; Write-SamLog "  Could not read the current icon: $($_.Exception.Message)" -Level Warning }

    return [pscustomobject]@{ Config = $cfg; IconFile = $icon; Blockers = @($blockers.ToArray()); NotCopied = @($notCopied.ToArray()) }
}

# The plan for one update. $Current = Get-SamAppForUpdate; $InstallerPath = the new file.
function New-SamUpdatePlan {
    param($Current, [string]$InstallerPath)
    $cfg = $Current.Config
    $dt = $cfg.DeploymentType
    $app = $cfg.Application
    $S = $global:SAM
    $inst = Get-SamInstallerFileInfo $InstallerPath

    $oldVersion = [string]$app.SoftwareVersion
    $split = Split-SamAppNameVersion ([string]$app.Name) $oldVersion
    if (-not $oldVersion) { $oldVersion = [string]$split.Version }
    $oldDetection = [string]$dt.DetectionMethod.ScriptText
    $oldDetectVer = Get-SamDetectionVersion $oldDetection

    $oldContent = ([string]$dt.ContentLocation).TrimEnd('\')
    $files = @()
    $blockers = New-Object System.Collections.ArrayList
    foreach ($b in @($Current.Blockers)) { [void]$blockers.Add($b) }
    if ($oldContent) {
        try { $files = @(Get-SamRelativeFiles $oldContent) }
        catch { [void]$blockers.Add("The current content folder cannot be read: $oldContent ($($_.Exception.Message))") }
    }

    $versions = New-Object System.Collections.ArrayList
    foreach ($v in @($oldVersion, $split.Version, $oldDetectVer)) {
        if ($v -and $v -match '^\d+(\.\d+)+$' -and -not $versions.Contains([string]$v)) { [void]$versions.Add([string]$v) }
    }
    $found = Find-SamOldInstaller -Folder $oldContent -Files $files -InstallCommand ([string]$dt.InstallCommand) -NewExtension $inst.Extension -OldVersions @($versions.ToArray())
    if ($found.OldInstaller) {
        $fv = Get-SamVersionFromText ([IO.Path]::GetFileNameWithoutExtension($found.OldInstaller)) -Last
        if ($fv -and -not $versions.Contains($fv)) { [void]$versions.Add($fv) }
    }
    # Version format: learned from the previous installer (software version and detection version separately)
    $oldInfo = $null
    if ($found.OldInstaller) {
        $op = [IO.Path]::Combine($oldContent, $found.OldInstaller)
        if ([IO.File]::Exists($op)) { $oldInfo = Get-SamInstallerFileInfo $op }
    }
    $notes = New-Object System.Collections.ArrayList
    $pickVer = {
        param([string]$OldValue, [string]$What)
        $rule = Find-SamVersionRule $oldInfo $OldValue
        $v = if ($rule) { Get-SamVersionByRule $inst $rule } else { '' }
        if ($rule -and $v) {
            [void]$notes.Add([pscustomobject]@{ Level = 'Info'; Text = "$What $v = the $($global:SamVersionRules[$rule]) of the new installer, as for the previous version ($OldValue)." })
            return @($v, $global:SamVersionRules[$rule])
        }
        if ($OldValue -and $inst.Version -and $inst.Extension -ne '.msi') {
            [void]$notes.Add([pscustomobject]@{ Level = 'Warning'; Text = "$What $($inst.Version) is the $($inst.VersionSource): the previous version ($OldValue) did not match any version of its installer - check it (the version list next to Software version shows every candidate)." })
        }
        return @([string]$inst.Version, [string]$inst.VersionSource)
    }
    $sv = & $pickVer $oldVersion 'Software version'
    $dvr = if ($oldDetectVer) { & $pickVer $oldDetectVer 'Detection version' } else { $sv }
    $oldCode = [string]$dt.ProductCode
    if (-not $oldCode -and $found.OldInstaller -and $found.OldInstaller.ToLower().EndsWith('.msi')) {
        $oldCode = [string](Get-SamMsiProperties ([IO.Path]::Combine($oldContent, $found.OldInstaller)))['ProductCode']
    }

    $newDir = if ($found.OldInstaller) { [IO.Path]::GetDirectoryName($found.OldInstaller) } else { '' }
    $fileRows = New-Object System.Collections.ArrayList
    foreach ($f in $files) {
        $isOld = ($f -eq $found.OldInstaller)
        $note = ''
        if ($isOld) { $note = "OLD installer ($($found.Reason)) - replaced by the new one" }
        elseif ($f -eq $found.Launcher) { $note = 'Launcher: the install command runs this file' }
        $size = 0; try { $size = (New-Object IO.FileInfo ([IO.Path]::Combine($oldContent, $f))).Length } catch { }
        [void]$fileRows.Add([pscustomobject]@{ Copy = (-not $isOld); Rel = $f; SizeKB = [math]::Ceiling($size / 1KB); Note = $note; IsNew = $false })
    }
    $newRel = if ($newDir) { [IO.Path]::Combine($newDir, $inst.Name) } else { $inst.Name }
    $newSize = 0; try { $newSize = (New-Object IO.FileInfo $InstallerPath).Length } catch { }
    [void]$fileRows.Add([pscustomobject]@{ Copy = $true; Rel = $newRel; SizeKB = [math]::Ceiling($newSize / 1KB); Note = "NEW installer (from $([IO.Path]::GetDirectoryName($InstallerPath)))"; IsNew = $true })

    $plan = [pscustomobject]@{
        OldName = [string]$app.Name; OldVersion = $oldVersion; OldVersions = @($versions.ToArray())
        BaseName = [string]$split.Base; OldDtName = [string]$dt.DeploymentTypeName
        OldContent = $oldContent; RepositoryPath = $(if ($S) { [string]$S.Settings.RepositoryPath } else { '' })
        OldInstall = [string]$dt.InstallCommand; OldUninstall = [string]$dt.UninstallCommand; OldRepair = [string]$dt.RepairCommand
        OldDetection = $oldDetection; OldDetectVersion = $oldDetectVer; DetectIsTemplate = [bool]$oldDetectVer
        OrNewer = [bool]($oldDetectVer -and (Test-SamDetectionCanOrNewer $oldDetection))
        OldCode = $oldCode; NewCode = [string]$inst.ProductCode
        Launcher = $found.Launcher; OldInstallerRel = $found.OldInstaller
        OldInstallerName = $(if ($found.OldInstaller) { [IO.Path]::GetFileName($found.OldInstaller) } else { '' })
        Installer = $inst; NewInstallerRel = $newRel
        NewVersion = [string]$sv[0]; DetectVersion = [string]$dvr[0]; VersionLabel = [string]$sv[1]
        VersionCandidates = @(Get-SamVersionCandidates $inst); VersionNotes = @($notes.ToArray())
        NewName = ''; NewDtName = ''; NewContent = ''; Install = ''; Uninstall = ''; Repair = ''; Detection = ''
        Files = @($fileRows.ToArray()); Hits = @()
        Supersede = $false; Distribute = [bool]($S -and $S.Settings.DPGroup)
        Config = $cfg; IconFile = [string]$Current.IconFile
        Blockers = @($blockers.ToArray()); NotCopied = @($Current.NotCopied)
    }
    Update-SamPlanProposals $plan
    return $plan
}

# The application config (Export-SamAppToJson shape) for the new version.
function New-SamUpdatedConfig {
    param($Plan)
    $P = $Plan
    $new = ($P.Config | ConvertTo-Json -Depth 12) | ConvertFrom-Json
    $name = ([string]$P.NewName).Trim()
    $content = ([string]$P.NewContent).Trim().TrimEnd('\') + '\'
    Set-SamJsonProp $new.Application 'Name' $name
    Set-SamJsonProp $new.Application 'LocalizedName' $name
    Set-SamJsonProp $new.Application 'SoftwareVersion' ([string]$P.NewVersion).Trim()
    Set-SamJsonProp $new.Application 'ReleaseDate' (Get-Date -Format 'yyyy-MM-dd')
    if ($P.IconFile -and [IO.File]::Exists($P.IconFile)) { Set-SamJsonProp $new.Application 'IconLocation' $P.IconFile }
    Set-SamJsonProp $new.DeploymentType 'DeploymentTypeName' ([string]$P.NewDtName).Trim()
    Set-SamJsonProp $new.DeploymentType 'ContentLocation' $content
    Set-SamJsonProp $new.DeploymentType 'InstallCommand' ([string]$P.Install).Trim()
    Set-SamJsonProp $new.DeploymentType 'UninstallCommand' ([string]$P.Uninstall).Trim()
    Set-SamJsonProp $new.DeploymentType 'RepairCommand' ([string]$P.Repair).Trim()
    Set-SamJsonProp $new.DeploymentType.DetectionMethod 'ScriptText' ([string]$P.Detection)
    if ($P.NewCode) { Set-SamJsonProp $new.DeploymentType 'ProductCode' $P.NewCode }
    Set-SamJsonProp $new.PathConfiguration 'CurrentVersion' ([string]$P.NewVersion).Trim()
    Set-SamJsonProp $new.PathConfiguration 'CurrentContentPath' $content
    return $new
}

function Get-SamPlanExcludes {
    param($Plan)
    return @($Plan.Files | Where-Object { -not $_.Copy -and -not $_.IsNew } | ForEach-Object { [IO.Path]::Combine($Plan.OldContent, $_.Rel) })
}

# The command window text: copy, add the installer, edits, create, supersede, distribute.
function Get-SamUpdateCommandText {
    param($Plan, $NewConfig)
    $P = $Plan
    $dst = ([string]$P.NewContent).Trim().TrimEnd('\')
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# ---- 1. new content folder: the current files except the ones left out')
    $lines.Add('Set-Location C:\')
    $lines.Add((Get-SamRobocopyCode -Source $P.OldContent -Destination $dst -ExcludeFiles (Get-SamPlanExcludes $P)))
    $lines.Add('# ---- 2. the new installer')
    $lines.Add('Copy-Item -LiteralPath ' + (Format-SamCode $P.Installer.FullPath) + ' -Destination ' + (Format-SamCode ([IO.Path]::Combine($dst, $P.NewInstallerRel))) + ' -Force')
    $ticked = @($P.Hits | Where-Object { $_.Apply })
    if ($ticked.Count) {
        $lines.Add('# ---- 3. references updated in the NEW copies (file encoding kept):')
        foreach ($h in $ticked) { $lines.Add(('#   {0} line {1} ({2}): {3}' -f $h.File, $h.Line, $h.Kind, $h.New.Trim())) }
    }
    $lines.Add("Set-Location '$($global:SAM.Settings.SiteCode):'")
    $create = Get-SamCreateCommandText -Configs @($NewConfig) -SkipContentCheck
    foreach ($l in ($create -split "`r`n")) { if ($l -notmatch '^(Import-Module|Set-Location|# ConfigMgr console)') { $lines.Add($l) } }
    if ($P.Supersede) {
        $lines.Add('# ---- supersede the current version (it is NOT uninstalled first)')
        $lines.Add('$newDt = Get-CMDeploymentType -ApplicationName ' + (Format-SamCode ([string]$P.NewName).Trim()))
        $lines.Add('$oldDt = Get-CMDeploymentType -ApplicationName ' + (Format-SamCode $P.OldName))
        $lines.Add('Add-CMDeploymentTypeSupersedence -SupersedingDeploymentType $newDt -SupersededDeploymentType $oldDt -IsUninstall $false')
    }
    if ($P.Distribute -and $global:SAM.Settings.DPGroup) {
        $lines.Add('Start-CMContentDistribution -ApplicationName ' + (Format-SamCode ([string]$P.NewName).Trim()) + ' -DistributionPointGroupName ' + (Format-SamCode ([string]$global:SAM.Settings.DPGroup)))
    }
    return (Get-SamCmCode -Lines $lines -Note "Create Application Update: $($P.OldName) -> $(([string]$P.NewName).Trim())")
}

# Does it. Returns $true when the application was created.
function Invoke-SamUpdatePlan {
    param($Plan, $NewConfig)
    $P = $Plan
    $S = $global:SAM
    $dst = ([string]$P.NewContent).Trim().TrimEnd('\')
    $name = ([string]$P.NewName).Trim()
    Write-SamLog "[$name] Create Application Update from $($P.OldName)"

    if (-not (Measure-SamStep "  Copy content to $dst" { Invoke-SamRobocopy -Source $P.OldContent -Destination $dst -ExcludeFiles (Get-SamPlanExcludes $P) })) { return $false }
    $target = [IO.Path]::Combine($dst, $P.NewInstallerRel)
    try {
        $dir = [IO.Path]::GetDirectoryName($target)
        if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
        Measure-SamStep "  Copy new installer $($P.Installer.Name)" { [IO.File]::Copy($P.Installer.FullPath, $target, $true) } | Out-Null
        Write-SamLog "  New installer: $target" -Level Success
    }
    catch { Write-SamLog "  Could not copy the new installer: $($_.Exception.Message)" -Level Error; return $false }
    try { [void](Invoke-SamReferenceEdits -Folder $dst -Hits $P.Hits) }
    catch { Write-SamLog "  Could not update the references: $($_.Exception.Message) - fix them in $dst, then create the application from the console." -Level Error; return $false }
    try { $S.App.LogAction("Update $($P.OldName) -> $name : content $dst") } catch { }

    if (-not (Measure-SamStep "Create: $name" { New-SamSccmAppFromConfig -Config $NewConfig })) { return $false }

    if ($P.Supersede) {
        try {
            Invoke-SamCM {
                $newDt = Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop
                $oldDt = Get-CMDeploymentType -ApplicationName $P.OldName -ErrorAction Stop
                Add-CMDeploymentTypeSupersedence -SupersedingDeploymentType $newDt -SupersededDeploymentType $oldDt -IsUninstall $false -ErrorAction Stop | Out-Null
            }
            Write-SamLog "  Supersedes $($P.OldName)" -Level Success
        }
        catch { Write-SamLog "  Could not add the supersedence: $($_.Exception.Message) - add it in the console." -Level Warning }
    }
    if ($P.Distribute -and $S.Settings.DPGroup) {
        try {
            Invoke-SamCM { Start-CMContentDistribution -ApplicationName $name -DistributionPointGroupName ([string]$S.Settings.DPGroup) -ErrorAction Stop | Out-Null }
            Write-SamLog "  Content distribution started to '$($S.Settings.DPGroup)'" -Level Success
        }
        catch { Write-SamLog "  Could not start content distribution: $($_.Exception.Message)" -Level Warning }
    }
    if ($P.IconFile) { try { [IO.File]::Delete($P.IconFile) } catch { } }
    Write-SamLog "[$name] created. Next: right-click it > Deploy... (test collection first)." -Level Success
    return $true
}
