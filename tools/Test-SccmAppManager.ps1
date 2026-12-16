<#
.SYNOPSIS
  Tests SCCM App Manager's "Create Application Update" without SCCM.
.DESCRIPTION
  Runs in Windows PowerShell 5.1 (the CI "SCCMAppManager check" workflow). Builds
  made-up content folders in a throw-away folder (a Chrome-style wrapper script, a
  direct MSI install, a script that finds its MSI by wildcard), then checks:
  version reading, old installer / launcher detection, proposals, reference hits,
  the copy + edits (robocopy, file encodings kept, old folder untouched), the
  config passed to the create step, the command window text, and the window
  (built, not shown: Apply version, ticks, Create checks).
  New-SamSccmAppFromConfig is replaced by a stub, so nothing is created anywhere.

  powershell -ExecutionPolicy Bypass -File tools\Test-SccmAppManager.ps1
#>
[CmdletBinding()]
param([string]$WorkDir = '')

$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot '..\projects\SCCMAppManager\Source'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Host "  ok    $Name" }
    else { $script:fail++; Write-Host "  FAIL  $Name $Detail" -ForegroundColor Red; if ($env:GITHUB_ACTIONS) { Write-Host "::error::$Name $Detail" } }
}

foreach ($m in 'Base\Services_Commands', 'Lite\SAM_Log', 'Lite\SAM_Helpers', 'Lite\SAM_Ui', 'Lite\SAM_Grid', 'Lite\SAM_Export', 'Lite\SAM_CopyEnv', 'Lite\SAM_Deploy', 'Lite\SAM_AppCreate', 'Lite\SAM_UpdatePlan', 'Lite\SAM_UpdateWizard') {
    $text = [System.IO.File]::ReadAllText((Join-Path $src "Modules\$m.psm1"))
    New-Module -Name (Split-Path $m -Leaf) -ScriptBlock ([scriptblock]::Create($text)) | Import-Module -Global -Force
}
# Engine / SCCM stand-ins
function global:Set-AppToolTip { param($Control, $Text) }
$global:Created = New-Object System.Collections.ArrayList
function global:New-SamSccmAppFromConfig { param($Config) [void]$global:Created.Add($Config); return $true }
function global:Invoke-SamAfterSccmChange { }

if (-not $WorkDir) { $WorkDir = Join-Path $(if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }) 'SamTest' }
if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force }
$repo = Join-Path $WorkDir 'Repo'
$logs = Join-Path $WorkDir 'Logs'
[void](New-Item -ItemType Directory -Path $logs -Force)
$app = [pscustomobject]@{ Theme = $null }
$app | Add-Member -MemberType ScriptMethod -Name Log -Value { param($l, $s, $t) Write-Host "        [$l] $t" }
$app | Add-Member -MemberType ScriptMethod -Name LogAction -Value { param($t) }
$app | Add-Member -MemberType ScriptMethod -Name SetStatus -Value { param($t, $l) }
$global:SAM = @{
    App = $app; Busy = $false; LastPump = [DateTime]::MinValue; Tabs = $null
    LogLines = (New-Object System.Collections.ArrayList); LogBoxes = (New-Object System.Collections.ArrayList)
    LogDir = $logs; PerfFile = ''
    Settings = @{ SiteCode = 'T01'; SiteServer = 'cm.example.test'; RepositoryPath = $repo; DPGroup = 'All DPs'; RobocopyThreads = 4; LocalRootResolved = $WorkDir; EnvLabel = 'Test' }
    Cache = @{ Loaded = $true; AppsByName = @{}; AppsByBase = @{}; FolderPaths = @('Browsers'); AppFolder = @{} }
}

function New-TestConfig([string]$Name, [string]$Version, [string]$Content, [string]$Install, [string]$Uninstall, [string]$Detection, [string]$Code) {
    $h = [ordered]@{
        ConfigVersion = '1.2'; ConfigType = 'SCCM Application Configuration'; SiteCode = 'T01'
        Application = [ordered]@{ Name = $Name; LocalizedName = $Name; SoftwareVersion = $Version; Publisher = 'Example'; Description = ''; Keywords = @(); IconLocation = $null; FolderPath = 'Browsers' }
        DeploymentType = [ordered]@{
            DeploymentTypeName = "$Name - Script"; Technology = 'Script'
            InstallCommand = $Install; UninstallCommand = $Uninstall; RepairCommand = ''; ContentLocation = $Content
            InstallationBehavior = [ordered]@{ Type = 'InstallForSystem' }; RebootBehavior = [ordered]@{ Type = 'BasedOnExitCode' }
            LogonRequirement = [ordered]@{ Type = 'WhetherOrNotUserLoggedOn' }; UserInteraction = [ordered]@{ Mode = 'Hidden' }
            ExecutionTime = [ordered]@{ MaximumMinutes = '120'; EstimatedMinutes = $null }
            DetectionMethod = [ordered]@{ Type = 'Script'; ScriptLanguage = 'PowerShell'; ScriptText = $Detection }
            ProductCode = $Code; InstallerFiles = [ordered]@{ PrimaryFile = $null }
        }
        PathConfiguration = [ordered]@{ AppBaseName = ($Name -replace '\s*[\d.]+$', ''); CurrentVersion = $Version; BaseUNCPath = $repo }
    }
    return (($h | ConvertTo-Json -Depth 10) | ConvertFrom-Json)
}
function Set-File([string]$Path, [string]$Text, $Encoding) {
    [void](New-Item -ItemType Directory -Path (Split-Path $Path) -Force)
    [IO.File]::WriteAllText($Path, $Text, $Encoding)
}
$utf8Bom = New-Object Text.UTF8Encoding($true)
$utf16 = New-Object Text.UnicodeEncoding($false, $true)
$detectTemplate = @'
# ==== CHANGE ONLY THESE TWO LINES ====
$displayname    = "Google Chrome"     # substring match (LIKE)
$displayversion = "130.0.6723.70"        # exact match
# =====================================
$uninstallPaths = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
'@
$oldCode = '{11111111-2222-3333-4444-555555555555}'
$newCode = '{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}'

# ---------------- helpers ----------------
Write-Host 'Helpers'
Check 'version from file name (last)' ((Get-SamVersionFromText 'Setup_x64_8.7.1' -Last) -eq '8.7.1')
Check 'no version in name' ((Get-SamVersionFromText 'setup') -eq '')
Check 'detection version read' ((Get-SamDetectionVersion $detectTemplate) -eq '130.0.6723.70')
$dt2 = Set-SamDetectionVersion $detectTemplate '131.0.1'
Check 'detection version set (one line, name kept)' ((Get-SamDetectionVersion $dt2) -eq '131.0.1' -and $dt2.Contains('$displayname    = "Google Chrome"') -and $dt2.Contains('# exact match'))
Check 'content path: version segment swapped' ((Get-SamProposedContentPath '\\srv\apps\Chrome\130.0\' @('130.0') '131.0' '' '') -eq '\\srv\apps\Chrome\131.0\')
Check 'content path: no version -> repository\base\version' ((Get-SamProposedContentPath '\\srv\apps\Chrome' @('130.0') '131.0' '\\repo' 'Chrome') -eq '\\repo\Chrome\131.0\')
Check 'app name: version swapped' ((Get-SamProposedAppName 'Google Chrome 130.0.6723.70' @('130.0.6723.70') '131.0.1' 'Google Chrome') -eq 'Google Chrome 131.0.1')
Check 'app name: no version -> base + version' ((Get-SamProposedAppName 'Notepad' @('8.6') '8.7' 'Notepad') -eq 'Notepad 8.7')
Check 'robocopy /XF added' ((Get-SamRobocopyArgs -Source 'C:\a' -Destination 'C:\b' -LogPath 'C:\l.log' -ExcludeFiles @('C:\a\old.msi')) -match '/XF "C:\\a\\old.msi"$')

Write-Host 'Deploy times'
$t = Get-Date '2026-12-15 17:22'
$opt = [pscustomobject]@{ CollectionName = 'Test'; Purpose = 'Required'; AvailableTime = $t; DeadlineTime = $t.AddHours(1); TimeBase = 'LocalTime'; Distribute = $false; AvailableNow = $true; DeadlineNow = $false }
$dp = Get-SamDeployParams -AppName 'X' -Opt $opt
Check 'available time kept as typed (marked UTC so the cmdlet does not shift it)' ($dp.AvailableDateTime.Kind -eq 'Utc' -and $dp.AvailableDateTime.ToString('yyyy-MM-dd HH:mm') -eq '2026-12-15 17:22' -and $dp.AvailableDateTime.ToUniversalTime() -eq $dp.AvailableDateTime)
Check 'deadline kept as typed' ($dp.DeadlineDateTime.Kind -eq 'Utc' -and $dp.DeadlineDateTime.ToString('HH:mm') -eq '18:22')
$dct = Get-SamDeployCommandText -AppNames @('X') -Opt $opt
Check 'command text shows the times and SpecifyKind' ($dct.Contains("[datetime]'2026-12-15T17:22:00'") -and $dct.Contains("SpecifyKind(`$dp.AvailableDateTime, 'Utc')") -and $dct.Contains("SpecifyKind(`$dp.DeadlineDateTime, 'Utc')"))

# ---------------- 1. Chrome: wrapper script that uninstalls first, then runs the MSI ----------------
Write-Host 'Wrapper script (Chrome)'
$old = Join-Path $repo 'Google Chrome\130.0.6723.70'
$oldMsi = 'googlechromestandaloneenterprise64_130.0.6723.70.msi'
$ps1 = "Get-Process chrome -ErrorAction SilentlyContinue | Stop-Process -Force`r`nStart-Process msiexec.exe -ArgumentList '/x $oldCode /qn' -Wait`r`nStart-Process msiexec.exe -ArgumentList '/i `"$oldMsi`" /qn /l*v C:\Windows\Logs\Chrome_130.0.6723.70.log' -Wait`r`n"
Set-File (Join-Path $old 'Install-Chrome.ps1') $ps1 $utf8Bom
Set-File (Join-Path $old 'Files\master_preferences.ini') "[chrome]`r`nversion=130.0.6723.70`r`nhomepage=https://intranet.example.test`r`n" $utf16
Set-File (Join-Path $old 'Files\readme.txt') "nothing to change here`r`n" (New-Object Text.UTF8Encoding($false))
Set-File (Join-Path $old $oldMsi) 'not a real msi' (New-Object Text.UTF8Encoding($false))
$newDir = Join-Path $WorkDir 'Downloads'
$newMsi = Join-Path $newDir 'googlechromestandaloneenterprise64_131.0.6778.86.msi'
Set-File $newMsi 'not a real msi either' (New-Object Text.UTF8Encoding($false))

$cfg = New-TestConfig 'Google Chrome 130.0.6723.70' '130.0.6723.70' $old 'powershell.exe -ExecutionPolicy Bypass -File Install-Chrome.ps1' "msiexec /x $oldCode /qn" $detectTemplate $oldCode
$cur = [pscustomobject]@{ Config = $cfg; IconFile = ''; Blockers = @(); NotCopied = @('Not copied: 1 requirement(s) (OS, architecture ...). Add them to the new deployment type in the console.') }
$plan = New-SamUpdatePlan -Current $cur -InstallerPath $newMsi
Check 'launcher found' ($plan.Launcher -eq 'Install-Chrome.ps1') "got '$($plan.Launcher)'"
Check 'old installer found (called by the script)' ($plan.OldInstallerRel -eq $oldMsi) "got '$($plan.OldInstallerRel)'"
Check 'new version from the file name' ($plan.NewVersion -eq '131.0.6778.86' -and $plan.Installer.VersionSource -eq 'file name') "got '$($plan.NewVersion)' / $($plan.Installer.VersionSource)"
Check 'detection version = new version' ($plan.DetectVersion -eq '131.0.6778.86')
Check 'old installer unticked, others ticked, new added' (
    -not @($plan.Files | Where-Object { $_.Rel -eq $oldMsi })[0].Copy -and
    @($plan.Files | Where-Object { $_.Copy -and -not $_.IsNew }).Count -eq 3 -and
    @($plan.Files | Where-Object { $_.IsNew -and $_.Rel -eq 'googlechromestandaloneenterprise64_131.0.6778.86.msi' }).Count -eq 1)
Check 'new name' ($plan.NewName -eq 'Google Chrome 131.0.6778.86') "got '$($plan.NewName)'"
Check 'new content folder' ($plan.NewContent -eq (Join-Path $repo 'Google Chrome\131.0.6778.86') + '\') "got '$($plan.NewContent)'"
Check 'install command unchanged (runs the script)' ($plan.Install -eq $plan.OldInstall)
Check 'detection script: $displayversion updated' ((Get-SamDetectionVersion $plan.Detection) -eq '131.0.6778.86' -and $plan.Detection.Contains('"Google Chrome"'))
$fileHit = @($plan.Hits | Where-Object { $_.File -eq 'Install-Chrome.ps1' -and $_.Kind -eq 'File name' })
$verHits = @($plan.Hits | Where-Object { $_.Kind -eq 'Version' })
Check 'reference: script names the old MSI (ticked)' ($fileHit.Count -eq 1 -and $fileHit[0].Apply -and $fileHit[0].Line -eq 3)
Check 'reference: versions in the script and the .ini' (@($verHits | Where-Object { $_.File -eq 'Install-Chrome.ps1' }).Count -ge 1 -and @($verHits | Where-Object { $_.File -like '*master_preferences.ini' }).Count -eq 1)
Check 'no hits in readme.txt' (@($plan.Hits | Where-Object { $_.File -like '*readme.txt' }).Count -eq 0)

# a real MSI would give the new ProductCode
$plan.NewCode = $newCode
Update-SamPlanProposals $plan
$codeHit = @($plan.Hits | Where-Object { $_.Kind -eq 'ProductCode' })
Check 'uninstall command gets the new ProductCode' ($plan.Uninstall -eq "msiexec /x $newCode /qn") "got '$($plan.Uninstall)'"
Check 'ProductCode in the wrapper script is NOT ticked' ($codeHit.Count -eq 1 -and -not $codeHit[0].Apply -and $codeHit[0].Note)
$checks = @(Get-SamPlanChecks -Plan $plan)
Check 'no blocking checks' (@($checks | Where-Object { $_.Level -eq 'Error' }).Count -eq 0) (($checks | ForEach-Object { $_.Text }) -join ' | ')
Check 'not-copied note shown' (@($checks | Where-Object { $_.Text -like 'Not copied: 1 requirement*' }).Count -eq 1)

$newCfg = New-SamUpdatedConfig -Plan $plan
$code = Get-SamUpdateCommandText -Plan $plan -NewConfig $newCfg
Check 'command text: robocopy without the old MSI' ($code -match 'robocopy' -and $code.Contains("/XF") -and $code.Contains($oldMsi))
Check 'command text: create cmdlets' ($code.Contains('New-CMApplication @app') -and $code.Contains('Add-CMScriptDeploymentType @dt'))
Check 'command text: no supersede when off' (-not $code.Contains('Add-CMDeploymentTypeSupersedence'))
$plan.Supersede = $true
Check 'command text: supersede when on' ((Get-SamUpdateCommandText -Plan $plan -NewConfig $newCfg).Contains('-IsUninstall $false'))
$plan.Supersede = $false; $plan.Distribute = $false

$ok = Invoke-SamUpdatePlan -Plan $plan -NewConfig $newCfg
$nd = $plan.NewContent.TrimEnd('\')
Check 'update ran' ([bool]$ok)
Check 'old MSI not copied, new MSI there' (-not (Test-Path (Join-Path $nd $oldMsi)) -and (Test-Path (Join-Path $nd 'googlechromestandaloneenterprise64_131.0.6778.86.msi')))
Check 'sub folder files copied' ((Test-Path (Join-Path $nd 'Files\readme.txt')) -and (Test-Path (Join-Path $nd 'Files\master_preferences.ini')))
$newPs1 = [IO.File]::ReadAllText((Join-Path $nd 'Install-Chrome.ps1'))
Check 'new script calls the new MSI' ($newPs1.Contains('googlechromestandaloneenterprise64_131.0.6778.86.msi') -and -not $newPs1.Contains($oldMsi))
Check 'new script: log name has the new version' ($newPs1.Contains('Chrome_131.0.6778.86.log'))
Check 'new script keeps the OLD code for the uninstall step' ($newPs1.Contains("/x $oldCode"))
Check 'new script keeps CRLF line endings' ($newPs1.Contains("Stop-Process -Force`r`n"))
$b = [IO.File]::ReadAllBytes((Join-Path $nd 'Install-Chrome.ps1'))
Check 'new script keeps its UTF-8 BOM' ($b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
$b = [IO.File]::ReadAllBytes((Join-Path $nd 'Files\master_preferences.ini'))
Check '.ini stays UTF-16 and is updated' ($b[0] -eq 0xFF -and $b[1] -eq 0xFE -and ([IO.File]::ReadAllText((Join-Path $nd 'Files\master_preferences.ini'))).Contains('version=131.0.6778.86'))
Check 'old folder untouched' (([IO.File]::ReadAllText((Join-Path $old 'Install-Chrome.ps1'))) -eq $ps1 -and (Test-Path (Join-Path $old $oldMsi)))
$c = $global:Created[$global:Created.Count - 1]
Check 'create got the new config' ($c.Application.Name -eq 'Google Chrome 131.0.6778.86' -and $c.Application.SoftwareVersion -eq '131.0.6778.86' -and
    $c.DeploymentType.ContentLocation -eq ($nd + '\') -and (Get-SamDetectionVersion $c.DeploymentType.DetectionMethod.ScriptText) -eq '131.0.6778.86' -and
    $c.DeploymentType.UninstallCommand -eq "msiexec /x $newCode /qn" -and $c.Application.FolderPath -eq 'Browsers')
Check 'folder now exists -> blocking check' (@(Get-SamPlanChecks -Plan $plan | Where-Object { $_.Level -eq 'Error' -and $_.Text -like '*already has files*' }).Count -eq 1)

# ---------------- 2. MSI run directly by the install command ----------------
Write-Host 'Direct MSI'
$old2 = Join-Path $repo 'Example App\2.1'
Set-File (Join-Path $old2 'ExampleApp_2.1.msi') 'x' (New-Object Text.UTF8Encoding($false))
Set-File (Join-Path $old2 'ExampleApp.mst') 'x' (New-Object Text.UTF8Encoding($false))
Set-File (Join-Path $newDir 'ExampleApp_2.2.msi') 'y' (New-Object Text.UTF8Encoding($false))
$det2 = "if (Test-Path 'C:\Program Files\Example\app.exe') { if ((Get-Item 'C:\Program Files\Example\app.exe').VersionInfo.ProductVersion -eq '2.1') { 'Installed' } }"
$cfg2 = New-TestConfig 'Example App 2.1' '2.1' $old2 'msiexec /i "ExampleApp_2.1.msi" TRANSFORMS="ExampleApp.mst" /qn' 'msiexec /x {22222222-2222-2222-2222-222222222222} /qn' $det2 ''
$plan2 = New-SamUpdatePlan -Current ([pscustomobject]@{ Config = $cfg2; IconFile = ''; Blockers = @(); NotCopied = @() }) -InstallerPath (Join-Path $newDir 'ExampleApp_2.2.msi')
Check 'no launcher' (-not $plan2.Launcher)
Check 'old MSI named in the install command' ($plan2.OldInstallerRel -eq 'ExampleApp_2.1.msi') "got '$($plan2.OldInstallerRel)'"
Check 'transform kept' (@($plan2.Files | Where-Object { $_.Rel -eq 'ExampleApp.mst' -and $_.Copy }).Count -eq 1)
Check 'install command points at the new MSI' ($plan2.Install -eq 'msiexec /i "ExampleApp_2.2.msi" TRANSFORMS="ExampleApp.mst" /qn') "got '$($plan2.Install)'"
Check 'non-standard detection: versions replaced' ($plan2.Detection.Contains("-eq '2.2'") -and -not $plan2.DetectIsTemplate)
Check 'non-standard detection: warning' (@(Get-SamPlanChecks -Plan $plan2 | Where-Object { $_.Text -like '*not the standard one*' }).Count -eq 1)
Check 'content folder 2.1 -> 2.2' ($plan2.NewContent -eq (Join-Path $repo 'Example App\2.2') + '\')

# ---------------- 3. script that finds its MSI by wildcard ----------------
Write-Host 'Wildcard script'
$old3 = Join-Path $repo 'Tool\5.0'
Set-File (Join-Path $old3 'install.ps1') "`$msi = Get-ChildItem `$PSScriptRoot -Filter *.msi | Select-Object -First 1`r`nStart-Process msiexec.exe -ArgumentList `"/i `"`"`$(`$msi.FullName)`"`" /qn`" -Wait`r`n" $utf8Bom
Set-File (Join-Path $old3 'tool-x64.msi') 'x' (New-Object Text.UTF8Encoding($false))
Set-File (Join-Path $newDir 'tool-x64-new.msi') 'y' (New-Object Text.UTF8Encoding($false))
$cfg3 = New-TestConfig 'Tool 5.0' '5.0' $old3 'powershell.exe -File install.ps1' '' ($detectTemplate -replace '130\.0\.6723\.70', '5.0') ''
$plan3 = New-SamUpdatePlan -Current ([pscustomobject]@{ Config = $cfg3; IconFile = ''; Blockers = @(); NotCopied = @() }) -InstallerPath (Join-Path $newDir 'tool-x64-new.msi')
Check 'launcher found' ($plan3.Launcher -eq 'install.ps1')
Check 'old MSI = the only .msi' ($plan3.OldInstallerRel -eq 'tool-x64.msi') "got '$($plan3.OldInstallerRel)'"
Check 'no version in the file name -> must be typed' (-not $plan3.NewVersion -and @(Get-SamPlanChecks -Plan $plan3 | Where-Object { $_.Level -eq 'Error' -and $_.Text -like 'Type the new version*' }).Count -eq 1)
Check 'script left alone (wildcard)' (@($plan3.Hits | Where-Object { $_.File -eq 'install.ps1' }).Count -eq 0)

# ---------------- the window (built, not shown) ----------------
Write-Host 'Window'
$ui = New-SamUpdateDialog -Plan $plan3
$st = $ui.State
Check 'window built' ($ui.Form -is [System.Windows.Forms.Form] -and $st.Boxes.Count -eq 9)
Check 'files grid filled' ($st.FilesGrid.Rows.Count -eq @($plan3.Files).Count)
Check 'Create refused without a version' (-not (& $st.TryCreate))
$st.Boxes['NewVersion'].Text = '5.1'
& $st.Apply
Check 'Apply version: name, folder, detection' ($plan3.NewName -eq 'Tool 5.1' -and $plan3.NewContent -eq (Join-Path $repo 'Tool\5.1') + '\' -and $plan3.DetectVersion -eq '5.1' -and (Get-SamDetectionVersion $plan3.Detection) -eq '5.1') "name '$($plan3.NewName)' folder '$($plan3.NewContent)' det '$($plan3.DetectVersion)'"
Check 'boxes show the new values' ($st.Boxes['NewName'].Text -eq 'Tool 5.1' -and $st.Boxes['DetectVersion'].Text -eq '5.1')
Check 'Create allowed now' ([bool](& $st.TryCreate)) $st.ChecksBox.Text
$st.Boxes['DetectVersion'].Text = '5.1.0'
$st.Boxes['NewVersion'].Text = '5.2'
& $st.Apply
Check 'a detection version changed on its own is kept' ($plan3.DetectVersion -eq '5.1.0' -and $plan3.NewName -eq 'Tool 5.2')
$st.Boxes['NewName'].Text = '  '
Check 'Create refused with an empty name' (-not (& $st.TryCreate))
$ui.Form.Dispose()
$plan.OldDetection = $plan.OldDetection -replace "`r", ''     # SCCM stores scripts with LF only
$plan.Detection = $plan.Detection -replace "`r", ''
$ui = New-SamUpdateDialog -Plan $plan
Check 'LF-only detection script shown one line per line' ($ui.State.Boxes['Detection'].Lines.Count -ge 5 -and $ui.State.Boxes['Detection'].Text.Contains("`r`n"))
Check 'CR LF conversion' ((ConvertTo-SamCrLf "a`nb`r`nc`rd") -eq "a`r`nb`r`nc`r`nd")
Check 'references grid filled' ($ui.State.RefsGrid.Rows.Count -eq @($plan.Hits).Count -and $ui.State.Tabs.TabPages[2].Text -like '3. References (*')
$ui.Form.Dispose()

Write-Host ''
if ($script:fail) { Write-Host "$script:fail check(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.'
exit 0
