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

foreach ($m in 'Base\Services_Commands', 'Lite\SAM_Log', 'Lite\SAM_Helpers', 'Lite\SAM_Ui', 'Lite\SAM_Grid', 'Lite\SAM_Export', 'Lite\SAM_CopyEnv', 'Lite\SAM_Deploy', 'Lite\SAM_AppCreate', 'Lite\SAM_UpdatePlan', 'Lite\SAM_UpdateWizard', 'Lite\SAM_Production', 'Lite\SAM_CollectionCheck') {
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
      if ($dn -like $namePat -and $dv -eq $displayversion) {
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

# ---------------- version format (file / product version) ----------------
Write-Host 'Version format'
$fake = [pscustomobject]@{ Name = 'npp.Installer.x64.exe'; Extension = '.exe'; FileVersion = '8.9.8.0'; ProductVersion = '8.98' }
Check 'rules: trimmed / 3 parts / product' ((Get-SamVersionByRule $fake 'FileTrim') -eq '8.9.8' -and (Get-SamVersionByRule $fake 'File3') -eq '8.9.8' -and (Get-SamVersionByRule $fake 'Product') -eq '8.98')
Check 'trim keeps 2 parts' ((Get-SamVersionByRule ([pscustomobject]@{ Name = 'x.exe'; Extension = '.exe'; FileVersion = '9.0.0.0' }) 'FileTrim') -eq '9.0')
Check 'learned: registry 8.9.8 -> file version trimmed' ((Find-SamVersionRule $fake '8.9.8') -eq 'FileTrim')
Check 'learned: registry 8.98 -> product version' ((Find-SamVersionRule $fake '8.98') -eq 'Product')
Check 'learned: build number dropped -> 3 parts' ((Find-SamVersionRule ([pscustomobject]@{ Name = 'setup.exe'; Extension = '.exe'; FileVersion = '140.13.0.9123'; ProductVersion = '140.13.0esr' }) '140.13.0') -eq 'File3')
Check 'nothing matches -> no rule' ((Find-SamVersionRule $fake '2024') -eq '')
Check 'default for an EXE: file version without .0, not the product version' ((Get-SamDefaultVersionRule $fake) -eq 'FileTrim')

# real EXEs with version resources (like Notepad++: file 8.9.x.0, product "8.9x")
function New-TestExe([string]$Path, [string]$FileVer, [string]$ProdVer) {
    [void](New-Item -ItemType Directory -Path (Split-Path $Path) -Force)
    $cs = "using System.Reflection; [assembly: AssemblyFileVersion(`"$FileVer`")] [assembly: AssemblyInformationalVersion(`"$ProdVer`")] [assembly: AssemblyProduct(`"Notepad++`")] public static class P { public static void Main() { } }"
    Add-Type -TypeDefinition $cs -OutputAssembly $Path -OutputType ConsoleApplication
}
$oldN = Join-Path $repo 'Notepad++\8.9.8'
New-TestExe (Join-Path $oldN 'npp.8.9.8.Installer.x64.exe') '8.9.8.0' '8.98'
New-TestExe (Join-Path $newDir 'npp.Installer.x64.exe') '8.9.9.0' '8.99'
$ni = Get-SamInstallerFileInfo (Join-Path $newDir 'npp.Installer.x64.exe')
Check 'EXE versions read' ($ni.FileVersion -eq '8.9.9.0' -and $ni.ProductVersion -eq '8.99') "file '$($ni.FileVersion)' product '$($ni.ProductVersion)'"
$detN = $detectTemplate -replace 'Google Chrome', 'Notepad++' -replace '130\.0\.6723\.70', '8.9.8'
$cfgN = New-TestConfig 'Notepad++ 8.9.8' '8.9.8' $oldN 'npp.8.9.8.Installer.x64.exe /S' '"%ProgramFiles%\Notepad++\uninstall.exe" /S' $detN ''
$planN = New-SamUpdatePlan -Current ([pscustomobject]@{ Config = $cfgN; IconFile = ''; Blockers = @(); NotCopied = @() }) -InstallerPath (Join-Path $newDir 'npp.Installer.x64.exe')
Check 'Notepad++: 8.9.9, not 8.99' ($planN.NewVersion -eq '8.9.9' -and $planN.DetectVersion -eq '8.9.9') "got '$($planN.NewVersion)' / '$($planN.DetectVersion)'"
Check 'Notepad++: note says it matched the previous version' (@($planN.VersionNotes | Where-Object { $_.Level -eq 'Info' -and $_.Text -like '*as for the previous version*' }).Count -ge 1)
Check 'Notepad++: every candidate offered' ((@($planN.VersionCandidates | ForEach-Object { $_.Value }) -join '|') -eq '8.9.9|8.9.9.0|8.99|8.9')
Check 'Notepad++: install command gets the new file' ($planN.Install -eq 'npp.Installer.x64.exe /S')
$ui = New-SamUpdateDialog -Plan $planN
Check 'version list in the window' ($ui.State.VersionList.Items.Count -eq 4 -and $ui.State.VersionList.Enabled)
$ui.State.Boxes['NewVersion'].Text = '8.99'; & $ui.State.Apply
Check 'picking another version applies it (detection follows)' ($planN.NewName -eq 'Notepad++ 8.99' -and $planN.DetectVersion -eq '8.99')
$ui.Form.Dispose()

# ---------------- "this version or newer" detection ----------------
Write-Host 'Detection: this version or newer'
$expr = '$(try { [version]$dv -ge [version]$displayversion } catch { $dv -eq $displayversion })'
$on = Set-SamDetectionOrNewer $detectTemplate
Check 'comparison replaced, comment updated' ($on.Contains($expr) -and $on.Contains('# this version or newer') -and -not $on.Contains('$dv -eq $displayversion)'))
Check 'applied once only' ((Set-SamDetectionOrNewer $on) -eq $on)
$cmp = [scriptblock]::Create($expr)
$displayversion = '140.17.0'
$dv = '140.18.0'; $r1 = & $cmp
$dv = '140.9.0';  $r2 = & $cmp
$dv = '140.17.0'; $r3 = & $cmp
$dv = '141.0';    $r4 = & $cmp
$displayversion = '8.6 build 12'; $dv = '8.6 build 12'; $r5 = & $cmp
Check 'newer counts as installed, older does not, numbers not text' ($r1 -and -not $r2 -and $r3 -and $r4) "$r1 $r2 $r3 $r4"
Check 'non-numeric version falls back to exact match' ([bool]$r5)
Check 'Chrome plan: or newer on by default' ($plan.OrNewer -and $plan.Detection.Contains('[version]$dv -ge'))
$ui = New-SamUpdateDialog -Plan $plan
$ui.State.OrNewer.Checked = $false
Check 'untick -> exact match again' (-not $plan.OrNewer -and -not $ui.State.Boxes['Detection'].Text.Contains('[version]') -and (Get-SamDetectionVersion $plan.Detection) -eq $plan.DetectVersion)
$ui.State.OrNewer.Checked = $true
Check 'tick -> or newer again' ($ui.State.Boxes['Detection'].Text.Contains('[version]$dv -ge'))
$ui.Form.Dispose()
Check 'non-standard detection: option off' (-not $plan2.OrNewer)

# ---------------- Deploy to production ----------------
Write-Host 'Deploy to production'
function New-Coll($Name, $Folder = '', $Type = 'Device') { [pscustomobject]@{ Name = $Name; ID = 'T01' + ('{0:X5}' -f (Get-Random -Maximum 99999)); Type = $Type; Members = 5; Folder = $Folder } }
function New-App($Name, $Base, $Ver) { [pscustomobject]@{ Name = $Name; BaseName = $Base; NameVersion = $Ver; Version = $Ver; Retired = $false } }
function New-Dep($App, $Coll, $Purpose) { [pscustomobject]@{ AssignmentID = [string](Get-Random -Minimum 1000 -Maximum 99999); AppName = $App; Collection = $Coll; Purpose = $Purpose } }
$colls = @((New-Coll 'Firefox Installed' 'Vulnerabilities'), (New-Coll 'Firefox Not Installed' 'Vulnerabilities'), (New-Coll 'Firefox ESR != 140.13.0' 'Vulnerabilities'),
    (New-Coll 'Test Lab'), (New-Coll 'Pilot PCs' 'Testing'), (New-Coll 'All Workstations' 'Master Collections'), (New-Coll 'Visio Available' 'Software'), (New-Coll 'All Users' '' 'User'))
$apps = @((New-App 'Firefox ESR 140.13.0' 'Firefox ESR' '140.13.0'), (New-App 'Firefox ESR 140.17.0' 'Firefox ESR' '140.17.0'), (New-App 'Visio 2024' 'Visio' '2024'), (New-App 'Zoom 6.1' 'Zoom' '6.1'))
$deps = @((New-Dep 'Firefox ESR 140.13.0' 'Firefox ESR != 140.13.0' 'Required'), (New-Dep 'Firefox ESR 140.13.0' 'Firefox Not Installed' 'Available'),
    (New-Dep 'Firefox ESR 140.13.0' 'Test Lab' 'Required'), (New-Dep 'Firefox ESR 140.13.0' 'Pilot PCs' 'Available'), (New-Dep 'Firefox ESR 140.17.0' 'Test Lab' 'Required'))
$cache = @{ Loaded = $true; Collections = $colls; CollectionsByName = @{}; AppsByName = @{}; AppsByBase = @{}; Assignments = $deps; DeployedTo = @{}; FolderPaths = @(); DeviceFolderPaths = @('Master Collections', 'Software', 'Testing', 'Vulnerabilities') }
foreach ($c in $colls) { $cache.CollectionsByName[$c.Name] = $c }
foreach ($a in $apps) { $cache.AppsByName[$a.Name] = $a; if (-not $cache.AppsByBase.ContainsKey($a.BaseName)) { $cache.AppsByBase[$a.BaseName] = New-Object System.Collections.ArrayList }; [void]$cache.AppsByBase[$a.BaseName].Add($a) }
foreach ($d in $deps) { if (-not $cache.DeployedTo.ContainsKey($d.AppName)) { $cache.DeployedTo[$d.AppName] = @{} }; $cache.DeployedTo[$d.AppName][$d.Collection] = $true }
$global:SAM.Cache = $cache
$global:SAM.Settings.TestCollection = 'Test Lab'; $global:SAM.Settings.TestFolder = 'Testing'
$global:SAM.Settings.LimitingCollection = 'All Workstations'; $global:SAM.Settings.CollectionFolder = 'Vulnerabilities'; $global:SAM.Settings.DeadlineDays = 3

Check 'versioned collection names spotted' ((Test-SamVersionedName 'Firefox ESR != 140.17.0') -and (Test-SamVersionedName 'Adobe Reader DC = 26.001.21431') -and -not (Test-SamVersionedName 'Firefox Installed'))
Check 'product names shortened' ((@(Get-SamProductNames 'Firefox ESR') -join '|') -eq 'Firefox ESR|Firefox')
Check 'test collections: setting + Testing folder' ((Get-SamTestCollectionSet).ContainsKey('Pilot PCs') -and (Get-SamTestCollectionSet).ContainsKey('Test Lab') -and -not (Get-SamTestCollectionSet).ContainsKey('Firefox Installed'))

# not admin
$pp = New-SamProductionPlan -App $cache.AppsByName['Firefox ESR 140.17.0'] -DisplayName 'Firefox'
Check 'copied from the previous version' ($pp.Mode -eq 'Previous' -and $pp.Previous -eq 'Firefox ESR 140.13.0')
Check 'versioned Required collection swapped for Firefox Installed' (@($pp.Rows | Where-Object { $_.Purpose -eq 'Required' -and $_.Collection -eq 'Firefox Installed' -and $_.Status -eq 'exists' }).Count -eq 1) (($pp.Rows | ForEach-Object { "$($_.Purpose)>$($_.Collection)>$($_.Status)" }) -join '; ')
Check 'Available kept, test collections left out' (@($pp.Rows).Count -eq 2 -and @($pp.Rows | Where-Object { $_.Collection -eq 'Firefox Not Installed' }).Count -eq 1)
Check 'older production deployments listed (not test ones)' (@($pp.Removes).Count -eq 2 -and -not @($pp.Removes | Where-Object { $_.Collection -in 'Test Lab', 'Pilot PCs' }).Count)
Check 'test deployment seen' ($pp.TestDeployed)
$ck = @(Get-SamProductionChecks -Plan $pp)
Check 'not admin: no errors, warning about old deployments' (-not @($ck | Where-Object { $_.Level -eq 'Error' }).Count -and @($ck | Where-Object { $_.Text -like '*admin password*' }).Count -eq 1)
Check 'not admin: no deletes in the command text' (-not (Get-SamProductionCommandText -Plan $pp).Contains('Remove-CMApplicationDeployment'))

# admin
function global:Invoke-SamRemoveDeployments { param($Deployments) }
$pp = New-SamProductionPlan -App $cache.AppsByName['Firefox ESR 140.17.0'] -DisplayName 'Firefox'
$code = Get-SamProductionCommandText -Plan $pp
Check 'command text: two deployments, two deletes, no new collections' ((([regex]::Matches($code, 'New-CMApplicationDeployment @dp')).Count -eq 2) -and (([regex]::Matches($code, 'Remove-CMApplicationDeployment')).Count -eq 2) -and -not $code.Contains('New-CMDeviceCollection'))
$o = @(Get-SamProductionOpts $pp)
Check 'Required gets the deadline in 3 days, Available none' ((@($o | Where-Object { $_.Purpose -eq 'Required' })[0].DeadlineTime - @($o)[0].AvailableTime).TotalDays -eq 3 -and $null -eq @($o | Where-Object { $_.Purpose -eq 'Available' })[0].DeadlineTime)

# new software, admin
$pv = New-SamProductionPlan -App $cache.AppsByName['Visio 2024']
Check 'new software, available to all: Installed + Not Installed created, manual Available found' ($pv.Mode -eq 'New' -and
    @($pv.Rows | Where-Object { $_.Collection -eq 'Visio Installed' -and $_.Status -eq 'will be created' -and $_.Purpose -eq 'Required' }).Count -eq 1 -and
    @($pv.Rows | Where-Object { $_.Collection -eq 'Visio Not Installed' -and $_.Status -eq 'will be created' }).Count -eq 1 -and
    @($pv.Rows | Where-Object { $_.Collection -eq 'Visio Available' -and $_.Status -eq 'exists' }).Count -eq 1)
$code = Get-SamProductionCommandText -Plan $pv
Check 'query / include / exclude / folder in the command text' ($code.Contains('ProductName like "%Visio%"') -and $code.Contains("-IncludeCollectionName 'All Workstations'") -and $code.Contains("-ExcludeCollectionName 'Visio Installed'") -and $code.Contains("'T01:\DeviceCollection\Vulnerabilities'"))
Check 'Installed created before Not Installed' ($code.IndexOf("New-CMDeviceCollection -Name 'Visio Installed'") -lt $code.IndexOf("New-CMDeviceCollection -Name 'Visio Not Installed'") -and $code.IndexOf("New-CMDeviceCollection -Name 'Visio Installed'") -ge 0)
$pv.Access = 'Licensed'; Set-SamProductionNewRows $pv
Check 'licensed: Required Installed + Available manual only' (@($pv.Rows).Count -eq 2 -and @($pv.Rows | Where-Object { $_.Collection -eq 'Visio Available' -and $_.Purpose -eq 'Available' }).Count -eq 1 -and @(Get-SamProductionCreates $pv).Count -eq 1)
$pv.Everyone = 'All Users'
Check 'a user collection as everyone is refused' (@(Get-SamProductionChecks -Plan $pv | Where-Object { $_.Level -eq 'Error' -and $_.Text -like '*everyone*' }).Count -eq 1)

$pz = New-SamProductionPlan -App $cache.AppsByName['Zoom 6.1']
$pz.Prefix = 'Zoom Client'; Update-SamProductionStatus $pz
Check 'prefix renames the new collections' (@($pz.Rows | Where-Object { $_.Collection -eq 'Zoom Client Installed' }).Count -eq 1 -and @($pz.Rows | Where-Object { $_.Collection -eq 'Zoom Client Not Installed' }).Count -eq 1)
Check 'no test deployment -> warning' (@(Get-SamProductionChecks -Plan $pz | Where-Object { $_.Text -like '*not deployed to a test*' }).Count -eq 1)

# running it (SCCM calls stubbed): collections, then deployments, then deletes
$global:Calls = New-Object System.Collections.ArrayList
function global:Invoke-SamCM { param($__CmBlock) & $__CmBlock }
foreach ($f in 'New-CMDeviceCollection', 'New-CMSchedule', 'Add-CMDeviceCollectionQueryMembershipRule', 'Add-CMDeviceCollectionIncludeMembershipRule', 'Add-CMDeviceCollectionExcludeMembershipRule', 'Move-CMObject', 'Get-CMDeviceCollection', 'Remove-CMApplicationDeployment') {
    Set-Item -Path "function:global:$f" -Value ([scriptblock]::Create("[void]`$global:Calls.Add('$f ' + (`$args -join ' ')); 'x'"))
}
function global:Get-SamSmsData { param($Query) $null }
$global:DeployOk = $true
function global:Invoke-SamDeployApp { param($AppName, $Opt) [void]$global:Calls.Add("Deploy $($Opt.Purpose) $($Opt.CollectionName)"); return $global:DeployOk }
$pv = New-SamProductionPlan -App $cache.AppsByName['Visio 2024']
Check 'run: ok' ([bool](Invoke-SamProductionPlan -Plan $pv))
$seq = @($global:Calls)
$iColl = [array]::IndexOf($seq, @($seq | Where-Object { $_ -like 'New-CMDeviceCollection*Visio Not Installed*' })[0])
$iDep = [array]::IndexOf($seq, @($seq | Where-Object { $_ -like 'Deploy *' })[0])
Check 'run: collections made before deploying' ($iColl -ge 0 -and $iDep -gt $iColl) ($seq -join ' | ')
Check 'run: three deployments' (@($seq | Where-Object { $_ -like 'Deploy *' }).Count -eq 3)
$global:Calls.Clear()
$pp = New-SamProductionPlan -App $cache.AppsByName['Firefox ESR 140.17.0'] -DisplayName 'Firefox'
[void](Invoke-SamProductionPlan -Plan $pp)
$seq = @($global:Calls)
Check 'run: old deployments deleted after the new ones' (@($seq | Where-Object { $_ -like 'Remove-CMApplicationDeployment*' }).Count -eq 2 -and [array]::IndexOf($seq, @($seq | Where-Object { $_ -like 'Remove-*' })[0]) -gt [array]::IndexOf($seq, @($seq | Where-Object { $_ -like 'Deploy *' })[-1])) ($seq -join ' | ')
$global:Calls.Clear(); $global:DeployOk = $false
Check 'run: a failed deployment keeps the old ones' (-not (Invoke-SamProductionPlan -Plan $pp) -and -not @($global:Calls | Where-Object { $_ -like 'Remove-*' }).Count)
$global:DeployOk = $true

# the window
$pv = New-SamProductionPlan -App $cache.AppsByName['Visio 2024']
$ui = New-SamProductionDialog -Plan $pv
$st = $ui.State
Check 'window built, every device collection in the dropdown' ($st.Everyone.Items.Count -eq 7 -and $st.Everyone.Text -eq 'All Workstations' -and $st.Grid.Rows.Count -eq 3)
Check 'Deploy allowed' ([bool](& $st.TryDeploy)) $st.ChecksBox.Text
$st.Everyone.Text = ''
Check 'Deploy refused without the everyone collection' (-not (& $st.TryDeploy))
$st.Everyone.Text = 'All Workstations'
& $st.SetAccess 'Licensed'
Check 'licensed in the window: two rows' ($st.Grid.Rows.Count -eq 2 -and $pv.Access -eq 'Licensed')
$ui.Form.Dispose()

# ---------------- Check product collections ----------------
Write-Host 'Check product collections'
$pc = New-SamCollectionCheckPlan -App $cache.AppsByName['Firefox ESR 140.17.0'] -DisplayName 'Firefox'
Check 'Firefox: Installed + Not Installed exist, Available missing and not ticked' (
    @($pc.Rows | Where-Object { $_.Collection -eq 'Firefox Installed' -and $_.Status -eq 'exists' }).Count -eq 1 -and
    @($pc.Rows | Where-Object { $_.Collection -eq 'Firefox Not Installed' -and $_.Status -eq 'exists' }).Count -eq 1 -and
    @($pc.Rows | Where-Object { $_.Kind -eq 'Available' -and $_.Status -eq 'will be created' -and -not $_.Use }).Count -eq 1) (($pc.Rows | ForEach-Object { "$($_.Collection)>$($_.Status)>$($_.Use)" }) -join '; ')
Check 'Firefox: nothing to create by default' (@(Get-SamProductionCreates $pc).Count -eq 0)
Check 'Firefox: the per-version collection listed with its deployment' (@($pc.OldCollections).Count -eq 1 -and $pc.OldCollections[0].Name -eq 'Firefox ESR != 140.13.0' -and $pc.OldCollections[0].Deployments -like 'Firefox ESR 140.13.0 (Required)*')
$pz = New-SamCollectionCheckPlan -App $cache.AppsByName['Zoom 6.1']
Check 'Zoom: Installed + Not Installed ticked to create, Available not' ((@(Get-SamProductionCreates $pz) | ForEach-Object { $_.Name }) -join '|' -eq 'Zoom Installed|Zoom Not Installed')
@($pz.Rows | Where-Object { $_.Kind -eq 'Available' })[0].Use = $true; Update-SamProductionStatus $pz
Check 'Zoom: ticking Available adds it' (@(Get-SamProductionCreates $pz).Count -eq 3)
$global:Calls.Clear()
Check 'Zoom: create ran' ([bool](Invoke-SamCollectionCreates $pz))
Check 'Zoom: three collections, no deployments' (@($global:Calls | Where-Object { $_ -like 'New-CMDeviceCollection*' }).Count -eq 3 -and -not @($global:Calls | Where-Object { $_ -like 'Deploy *' }).Count) ($global:Calls -join ' | ')
$ui = New-SamCollectionCheckDialog -Plan (New-SamCollectionCheckPlan -App $cache.AppsByName['Zoom 6.1'])
Check 'window: 3 rows, old collections grid, Create enabled' ($ui.State.Grid.Rows.Count -eq 3 -and $ui.State.CreateButton.Enabled -and [bool](& $ui.State.TryCreate))
$ui.Form.Dispose()
$ui = New-SamCollectionCheckDialog -Plan $pc
Check 'window: nothing missing -> Create disabled, old collection shown' (-not $ui.State.CreateButton.Enabled -and $ui.State.OldGrid.Rows.Count -eq 1)
$ui.Form.Dispose()

# ---------------- folder for new collections ----------------
Write-Host 'Collection folder'
$mf = @(Get-SamMissingFolders 'Software\Vendors\Zoom')
Check 'missing folders: only the new levels, in order' ($mf.Count -eq 2 -and $mf[0].Path -eq 'Software\Vendors' -and $mf[0].Parent -eq 'T01:\DeviceCollection\Software' -and $mf[1].Name -eq 'Zoom' -and $mf[1].Parent -eq 'T01:\DeviceCollection\Software\Vendors') (($mf | ForEach-Object { "$($_.Parent)|$($_.Name)" }) -join '; ')
Check 'existing folder: nothing to create' (@(Get-SamMissingFolders 'vulnerabilities').Count -eq 0 -and @(Get-SamMissingFolders '').Count -eq 0)
function global:New-SamCmFolder { param($Parent, $Name) [void]$global:Calls.Add("NewFolder $Parent\$Name") }
$pf = New-SamCollectionCheckPlan -App $cache.AppsByName['Zoom 6.1']
$pf.Folder = 'Software\Vendors'
$cl = (@(Get-SamCollectionCreateLines $pf) -join "`n")
Check 'command text creates the folder first' ($cl.Contains("New-Item -Path 'T01:\DeviceCollection\Software' -Name 'Vendors' -ItemType Directory") -and $cl.IndexOf('New-Item') -lt $cl.IndexOf('New-CMDeviceCollection'))
Check 'checks say a folder will be created' (@(Get-SamCollectionCheckChecks -Plan $pf | Where-Object { $_.Text -eq 'New folder: Device Collections\Software\Vendors' }).Count -eq 1)
$global:Calls.Clear()
[void](Invoke-SamCollectionCreates $pf)
$seq = @($global:Calls)
Check 'run: folder made once, before the collections, collections moved into it' ($seq[0] -eq 'NewFolder T01:\DeviceCollection\Software\Vendors' -and @($seq | Where-Object { $_ -like 'NewFolder*' }).Count -eq 1 -and @($seq | Where-Object { $_ -like 'Move-CMObject*Software\Vendors*' }).Count -eq 2) ($seq -join ' | ')
Check 'run: the new folder is known afterwards' (@(Get-SamMissingFolders 'Software\Vendors').Count -eq 0)
$ui = New-SamCollectionCheckDialog -Plan (New-SamCollectionCheckPlan -App $cache.AppsByName['Zoom 6.1'])
Check 'window: folder is a dropdown of the folders' ($ui.State.Folder -is [System.Windows.Forms.ComboBox] -and $ui.State.Folder.Items.Count -ge 4 -and $ui.State.Folder.Text -eq 'Vulnerabilities')
$ui.Form.Dispose()

Write-Host ''
if ($script:fail) { Write-Host "$script:fail check(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.'
exit 0
