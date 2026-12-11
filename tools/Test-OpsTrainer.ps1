<#
.SYNOPSIS
  Tests Ops Trainer's services without the UI (tasks, progress, discovery runner, packs).
.DESCRIPTION
  Runs in Windows PowerShell 5.1 (the CI "OpsTrainer check" workflow) so 5.1
  compatibility is tested too. Uses a throw-away data folder and made-up names
  (example.test); nothing is contacted except a discovery run that is expected to
  fail early on a machine that is not in a domain.
  Also checks that the embedded discovery scripts stay read-only: only an
  allow-list of Set-/New-/Remove-/Add-/Move-/Restart- commands may appear
  (local session helpers like New-Item for the output folder).

  powershell -ExecutionPolicy Bypass -File tools\Test-OpsTrainer.ps1
#>
[CmdletBinding()]
param([string]$WorkDir = '')

$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot '..\projects\OpsTrainer\Source'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:fail = 0
$global:OpsTestErrors = New-Object System.Collections.ArrayList
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Host "  ok    $Name" }
    else { $script:fail++; Write-Host "  FAIL  $Name $Detail" -ForegroundColor Red; if ($env:GITHUB_ACTIONS) { Write-Host "::error::$Name $Detail" } }
}

foreach ($m in 'Base\Services_Environment', 'Base\Services_Commands', 'Base\Services_Filter', 'Lite\Services_OpsData', 'Lite\Services_OpsScripts', 'Lite\Services_OpsDiscovery', 'Lite\Services_OpsPack', 'Lite\Services_OpsGlossary', 'Lite\Services_OpsStyle', 'Lite\Services_OpsReport', 'Lite\Services_OpsAnswers') {
    $text = [System.IO.File]::ReadAllText((Join-Path $src "Modules\$m.psm1"))
    New-Module -Name (Split-Path $m -Leaf) -ScriptBlock ([scriptblock]::Create($text)) | Import-Module -Global -Force
}

function New-TestApp([string]$Root, [hashtable]$Settings) {
    if (Test-Path $Root) { Remove-Item $Root -Recurse -Force }
    $cfg = Join-Path $Root 'Built-in'      # template 1.3: <Settings>\Built-in holds the built-in copies
    [void](New-Item -ItemType Directory -Path $cfg -Force)
    Copy-Item (Join-Path $src 'Config\*.json') $cfg
    $a = [pscustomobject]@{ LocalAppData = $Root; BuiltInDir = $cfg; DataRoot = $Root; Version = '1.0.0'; Tier = 'User'; CanEditDefaults = $false; PortableData = $true; ActiveName = 'Default'; Settings = $Settings }
    $a | Add-Member -MemberType ScriptMethod -Name GetSetting -Value { param($k) if ($this.Settings.ContainsKey($k)) { [string]$this.Settings[$k] } else { '' } }
    $a | Add-Member -MemberType ScriptMethod -Name Log -Value { param($l, $s, $t) Write-Host "        [$l] $s $t"; if ($l -eq 'ERROR') { [void]$global:OpsTestErrors.Add("$s $t") } }
    $a | Add-Member -MemberType ScriptMethod -Name LogAction -Value { param($t) }
    $a | Add-Member -MemberType ScriptMethod -Name SetStatus -Value { param($t, $l) }
    $a | Add-Member -MemberType ScriptMethod -Name Diag -Value { param($s, $t) }
    return $a
}

if (-not $WorkDir) { $WorkDir = Join-Path $(if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }) 'OpsTrainerTest' }
$App = New-TestApp (Join-Path $WorkDir 'A') @{
    Domain = 'corp.example.test'; OpsAdDomains = 'corp.example.test, dmz.example.test'; OpsStaleDays = '120'
    OpsCmSiteCode = 'P01'; OpsCmSiteServer = 'cm01.example.test'; OpsVcServers = 'vc1.example.test vc2.example.test'; OpsCtxStoreFrontOnly = 'True'
}
Write-Host "PowerShell $($PSVersionTable.PSVersion) - data: $($App.LocalAppData)"

# ---- content ----
Write-Host 'Content'
$tasks = @(Get-OpsTaskList -App $App)
Check 'tasks loaded (142)' ($tasks.Count -eq 142) "got $($tasks.Count)"
Check 'task IDs unique' (@($tasks.ID | Sort-Object -Unique).Count -eq $tasks.Count)
$bad = @($tasks | Where-Object { $_.ID -notmatch '^(GEN|AD|CM|CTX|VC)-\d+$' -or (Get-OpsAreaPrefix $_.Area) -ne ($_.ID -split '-')[0] })
Check 'IDs follow GEN-/AD-/CM-/CTX-/VC- and match their area' ($bad.Count -eq 0) (($bad | ForEach-Object ID) -join ',')
Check 'frequencies known' (@($tasks | Where-Object { (Get-OpsFrequencies) -notcontains $_.Frequency }).Count -eq 0)
$qs = @(Get-OpsQuestions -App $App)
Check 'questions loaded (81, one question each)' ($qs.Count -eq 81) "got $($qs.Count)"
Check 'question IDs unique' (@($qs.ID | Sort-Object -Unique).Count -eq $qs.Count)
Check 'per-technology question filter' (@(Get-OpsQuestions -App $App -Code 'VC').Count -eq 12)
Check 'every question has a type' (@($qs | Where-Object { @('Text', 'YesNo', 'Choice', 'Number', 'Date') -notcontains $_.Type }).Count -eq 0)
Check 'env key = Domain' ((Get-OpsEnvKey -App $App) -eq 'corp.example.test')

# ---- your tasks ----
Write-Host 'Your tasks'
$id = New-OpsTaskId -App $App -Prefix 'AD'
Check 'next AD id is AD-41' ($id -eq 'AD-41') "got $id"
Save-OpsMyTask -App $App -Task ([pscustomobject]@{ ID = $id; Area = 'Active Directory'; Frequency = '3-Weekly'; Task = 'Test task'; Why = ''; How = ''; Comments = '' })
Check 'own task added' (@(Get-OpsTaskList -App $App).Count -eq 143)
Check 'own task source Mine' ((@(Get-OpsTaskList -App $App) | Where-Object ID -eq $id).Source -eq 'Mine')
Check 'next AD id after it is AD-42' ((New-OpsTaskId -App $App -Prefix 'AD') -eq 'AD-42')
$t1 = @(Get-OpsTaskList -App $App) | Where-Object ID -eq 'AD-01'
Save-OpsMyTask -App $App -Task ([pscustomobject]@{ ID = 'AD-01'; Area = $t1.Area; Frequency = $t1.Frequency; Task = 'EDITED'; Why = $t1.Why; How = $t1.How; Comments = '' })
$e = @(Get-OpsTaskList -App $App) | Where-Object ID -eq 'AD-01'
Check 'shipped task edited' ($e.Task -eq 'EDITED' -and $e.Source -eq 'Edited')
Remove-OpsMyTask -App $App -Id 'AD-01'
$e = @(Get-OpsTaskList -App $App) | Where-Object ID -eq 'AD-01'
Check 'edit dropped - shipped text back' ($e.Task -eq $t1.Task -and $e.Source -eq 'Shipped')
Remove-OpsMyTask -App $App -Id $id
Check 'own task deleted' (@(Get-OpsTaskList -App $App).Count -eq 142)
Check 'deleted ID not reused' ((New-OpsTaskId -App $App -Prefix 'AD') -eq 'AD-42')

# ---- progress and answers ----
Write-Host 'Progress and answers'
Save-OpsProgressItem -App $App -Id 'GEN-01' -Status 'Done' -LastDone '2026-01-01' -Notes "line1`r`nline2 'quoted' ""dq"""
Save-OpsProgressItem -App $App -Id 'AD-02' -Status 'Learning' -LastDone '' -Notes ''
$p = Get-OpsProgress -App $App
Check 'progress saved' ($p['GEN-01'].Status -eq 'Done' -and $p['GEN-01'].Notes -like "*'quoted'*" -and $p.Count -eq 2)
Check 'progress file per domain' (Test-Path (Join-Path $App.LocalAppData 'Training\Progress\corp.example.test.json'))
Save-OpsAnswer -App $App -Id 'Q-AD-01' -Answer 'Yes - two tiers'
Check 'answer saved' ((Get-OpsAnswers -App $App)['Q-AD-01'].Answer -eq 'Yes - two tiers')
Check 'due: discovery not done' ((Get-OpsDueText -Frequency '1-Discovery' -Status 'Learning' -LastDone '') -eq 'To learn')
Check 'due: discovery done' ((Get-OpsDueText -Frequency '1-Discovery' -Status 'Done' -LastDone '') -eq '')
Check 'due: daily never done' ((Get-OpsDueText -Frequency '2-Daily' -Status 'Not started' -LastDone '') -eq 'Due')
Check 'due: weekly overdue' ((Get-OpsDueText -Frequency '3-Weekly' -Status 'Done' -LastDone (Get-Date).AddDays(-10).ToString('yyyy-MM-dd')) -eq 'Overdue 3d')
Check 'due: monthly next' ((Get-OpsDueText -Frequency '4-Monthly' -Status 'Done' -LastDone (Get-Date).ToString('yyyy-MM-dd')) -like 'Next *')

# ---- answers from 1.0 (combined questions) move to the split ones ----
Write-Host 'Answer migration'
$M = New-TestApp (Join-Path $WorkDir 'M') @{ Domain = 'old.example.test' }
$v1 = Join-Path $M.LocalAppData 'Training\Answers\old.example.test.json'
[void](New-Item -ItemType Directory -Path (Split-Path $v1) -Force)
[System.IO.File]::WriteAllText($v1, '{ "Environment": "old.example.test", "Items": [ { "ID": "Q-AD-05", "Answer": "reset 2025", "UpdatedUtc": "2026-01-01T00:00:00Z" }, { "ID": "Q-VC-01", "Answer": "two", "UpdatedUtc": "2026-01-01T00:00:00Z" } ] }')
$ma = Get-OpsAnswers -App $M
Check 'v1 krbtgt answer -> new Q-AD-15' ($ma['Q-AD-15'].Answer -eq 'reset 2025' -and $ma['Q-AD-15'].Source -eq 'Manual') (($ma.Keys) -join ',')
Check 'v1 vCenter answer -> new Q-VC-01' ($ma['Q-VC-01'].Answer -eq 'two')
Check 'v1 file kept as .v1' (Test-Path ($v1 + '.v1'))
Check 'migrated once' (@((Get-OpsAnswers -App $M).Keys).Count -eq 2)

# ---- settings, notes, glossary ----
Write-Host 'Settings, notes, glossary'
Save-OpsDomainSettings -App $App -Values @{ OpsCmSiteCode = 'P02'; OpsCmSiteServer = 'cm02.example.test' }
$ds = Get-OpsDomainSettings -App $App
Check 'domain settings saved and win over the environment' ($ds['OpsCmSiteCode'] -eq 'P02' -and $ds['OpsVcServers'] -eq 'vc1.example.test vc2.example.test')
Save-OpsDomainSettings -App $App -Values @{ OpsCmSiteCode = 'P01'; OpsCmSiteServer = 'cm01.example.test' }
Add-OpsNote -App $App -Code 'AD' -Text 'Two DCs in HQ, one in the branch.'
Check 'note saved' (@(Get-OpsNotes -App $App -Code 'AD').Count -eq 1 -and @(Get-OpsNotes -App $App -Code 'CM').Count -eq 0)
[void](Get-OpsGlossary -App $App)
$terms = @(Find-OpsGlossaryTerms -Text 'Check the FSMO roles on both DCs and the krbtgt password; dr. no is not DR.' | ForEach-Object { [string]$_.Entry.Term })
Check 'glossary finds FSMO, DC (plural), krbtgt, DR (case-sensitive)' (($terms -join ',') -eq 'FSMO,DC,krbtgt,DR') ($terms -join ',')
Check 'glossary tip text' ((Get-OpsGlossaryTipText -Text 'the SCCM MP') -match 'Management Point')
$pe = @(foreach ($pl in 'SCCM', 'Citrix') { $e = $null; [void][System.Management.Automation.Language.Parser]::ParseInput((Get-OpsDetectCode -Platform $pl), [ref]$null, [ref]$e); @($e).Count }) -join ','
Check 'detect code parses' ($pe -eq '0,0') $pe
$rd = Test-OpsDiscoveryReady -App $App -Platform 'vCenter'
Check 'readiness check runs' ($null -ne $rd -and $null -ne $rd.Ready)

# ---- made-up AD discovery runs -> report and auto answers ----
Write-Host 'Report and auto answers'
foreach ($stamp in '20261101_0900', '20261201_0900') {
    $run = Join-Path $App.LocalAppData "Discovery\corp.example.test\AD\$stamp"
    $dom = Join-Path $run 'corp.example.test'
    [void](New-Item -ItemType Directory -Path $dom -Force)
    [pscustomobject]@{ Name = 'corp.example.test'; ForestMode = 'Windows2016Forest'; Domains = 'corp.example.test' } | Export-Csv (Join-Path $run 'Forest.csv') -NoTypeInformation -Encoding UTF8
    [pscustomobject]@{ RecycleBinEnabled = 'True'; WindowsLAPSSchema = 'True'; LegacyLAPSSchema = 'False' } | Export-Csv (Join-Path $run 'Forest_Features.csv') -NoTypeInformation -Encoding UTF8
    $dcs = @([pscustomobject]@{ HostName = 'dc01'; Site = 'HQ'; OperatingSystem = 'Windows Server 2022' })
    if ($stamp -eq '20261201_0900') { $dcs += [pscustomobject]@{ HostName = 'dc02'; Site = 'Branch'; OperatingSystem = 'Windows Server 2025' } }
    $dcs | Export-Csv (Join-Path $dom 'DomainControllers.csv') -NoTypeInformation -Encoding UTF8
    1..250 | ForEach-Object { [pscustomobject]@{ Name = "SRV$_"; OperatingSystem = $(if ($_ % 3) { 'Windows Server 2022' } else { 'Windows Server 2016' }); Enabled = 'True' } } | Export-Csv (Join-Path $dom 'Servers.csv') -NoTypeInformation -Encoding UTF8
    [pscustomobject]@{ Name = 'krbtgt'; PasswordLastSet = '2024-05-01 10:00:00' } | Export-Csv (Join-Path $dom 'krbtgt.csv') -NoTypeInformation -Encoding UTF8
    [pscustomobject]@{ Group = 'Domain Admins'; Name = 'Admin One'; SamAccountName = 'admin1'; objectClass = 'user'; distinguishedName = 'CN=Admin One,OU=Admins,DC=corp'; Note = 'wide-row-marker' } | Export-Csv (Join-Path $dom 'PrivilegedGroupMembers.csv') -NoTypeInformation -Encoding UTF8
    [pscustomobject]@{ Result = 'None found'; Collected = (Get-Date) } | Export-Csv (Join-Path $dom 'Trusts.csv') -NoTypeInformation -Encoding UTF8
    Set-Content -Path (Join-Path $dom 'dcdiag_errors_only.txt') -Value ''
    Set-Content -Path (Join-Path $run 'run.log') -Value 'start', "ERROR: The term 'dfsrmig' is not recognized (sample)"
    Write-OpsRunInfo -Path $run -Info ([ordered]@{ Platform = 'AD'; Environment = 'corp.example.test'; Script = 'Discover-AD.ps1'; Computer = 'TESTPC'; StartedUtc = "$($stamp.Substring(0,4))-$($stamp.Substring(4,2))-$($stamp.Substring(6,2))T09:00:00Z"; FinishedUtc = ''; Result = 'Completed with errors (see run.log)' })
}
Save-OpsAnswer -App $App -Id 'Q-AD-17' -Answer 'No' -Source Manual    # Recycle Bin: my answer must win
$n = Update-OpsAutoAnswers -App $App
$aa = Get-OpsAnswers -App $App
Write-Host "        $n answer(s) filled"
Check 'auto: forest' ($aa['Q-GEN-02'].Answer -eq 'Only one domain' -and $aa['Q-GEN-02'].Source -eq 'Discovered') ([string]$aa['Q-GEN-02'].Answer)
Check 'auto: krbtgt date' ($aa['Q-AD-15'].Answer -eq '2024-05-01') ([string]$aa['Q-AD-15'].Answer)
Check 'auto: LAPS' ($aa['Q-AD-18'].Answer -eq 'Windows LAPS')
Check 'auto: DCs and sites' ($aa['Q-AD-20'].Answer -eq '2 DC(s) in 2 site(s)') ([string]$aa['Q-AD-20'].Answer)
Check 'auto: evidence names the file' ($aa['Q-AD-20'].Evidence -like '*DomainControllers.csv*')
Check 'manual answer wins, discovery kept as suggestion' ($aa['Q-AD-17'].Answer -eq 'No' -and $aa['Q-AD-17'].Source -eq 'Manual' -and $aa['Q-AD-17'].Suggested -like 'Yes*')
Check 'auto again: nothing new' ((Update-OpsAutoAnswers -App $App) -eq 0)
$rtf = New-OpsPlatformReport -App $App -Code 'AD'
Check 'report is RTF' ($rtf.StartsWith('{\rtf1'))
foreach ($want in 'DISCOVERED', 'ENTERED MANUALLY', 'Domain controllers', 'Why it matters', 'Problems during the run', 'Changed since the previous run', 'By OperatingSystem', 'Same as the previous run') {
    Check "report shows: $want" ($rtf.Contains($want))
}
Check 'report summarizes 250 servers (no full list)' ($rtf.Contains('250') -and -not $rtf.Contains('SRV249'))
Check 'report lists the DCs' ($rtf.Contains('dc02'))
Check 'report shows wide rows as cards' ($rtf.Contains('wide-row-marker') -and $rtf.Contains('Admin One'))
$rtf2 = New-OpsPlatformReport -App $App -Code 'CM'
Check 'report with no run' ($rtf2.Contains('Nothing discovered yet'))

# ---- discovery parameters and scripts ----
Write-Host 'Discovery'
$ad = Get-OpsDiscoveryParams -App $App -Platform 'AD'
Check 'AD params' (@($ad.Params['Domains']).Count -eq 2 -and $ad.Params['StaleDays'] -eq 120 -and @($ad.Missing).Count -eq 0)
$cm = Get-OpsDiscoveryParams -App $App -Platform 'SCCM'
Check 'SCCM params' ($cm.Params['SiteCode'] -eq 'P01' -and @($cm.Missing).Count -eq 0)
$vc = Get-OpsDiscoveryParams -App $App -Platform 'vCenter'
Check 'vCenter params' (@($vc.Params['vCenter']).Count -eq 2)
$ctx = Get-OpsDiscoveryParams -App $App -Platform 'Citrix'
Check 'Citrix StoreFrontOnly' ($ctx.Params['StoreFrontOnly'] -eq $true)
$call = Format-OpsCallText -Platform 'AD' -Params $ad.Params
Check 'call text' ($call -eq ".\Discover-AD.ps1 -Domains @('corp.example.test', 'dmz.example.test') -StaleDays 120") $call
$vc.Params['Credential'] = New-Object System.Management.Automation.PSCredential('reader', (ConvertTo-SecureString 'not-a-real-secret' -AsPlainText -Force))
$vtext = Get-OpsDiscoveryCommandText -Platform 'vCenter' -Params $vc.Params
Check 'credential never in the shown code' ($vtext -notmatch 'not-a-real-secret' -and $vtext -match '-Credential \(Get-Credential\)')
$empty = New-TestApp (Join-Path $WorkDir 'E') @{}
Check 'missing SCCM settings reported' (@((Get-OpsDiscoveryParams -App $empty -Platform 'SCCM').Missing).Count -eq 2)

$allowed = 'New-Item', 'New-PSDrive', 'New-Object', 'Set-Location', 'Set-PowerCLIConfiguration', 'Add-PSSnapin', 'Add-Member', 'New-TimeSpan'
foreach ($pl in Get-OpsPlatforms) {
    $txt = Get-OpsDiscoveryScript -Platform $pl
    $tok = $null; $err = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($txt, [ref]$tok, [ref]$err)
    Check "$pl script parses" (@($err).Count -eq 0) (@($err | ForEach-Object Message) -join '; ')
    $cmds = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
    $risky = @($cmds | Where-Object { $_ -match '^(Set|New|Remove|Add|Move|Restart|Enable|Disable|Install|Uninstall|Start|Stop|Invoke|Clear|Reset|Update|Rename|Grant|Revoke|Unlock)-' -and $allowed -notcontains $_ -and $_ -notmatch '^(Start|Stop)-Transcript$' })
    Check "$pl script read-only (no changing cmdlets)" ($risky.Count -eq 0) ($risky -join ', ')
    Check "$pl script has -NoTranscript" ($txt -match '\[switch\]\$NoTranscript')
}
$adText = Get-OpsDiscoveryScript -Platform 'AD'
Check 'AD native tools read-only' ($adText -notmatch 'repadmin\s+/(sync|syncall|add|del|options|replicate|rehost|removelingeringobjects)' -and $adText -notmatch 'w32tm\s+/(config|resync|register|unregister)' -and $adText -notmatch 'dfsrmig\s+/setglobalstate')

# ---- the background runner (expected to stop at once: no CM console on a build machine) ----
$out = New-OpsRunFolder -App $App -Platform 'SCCM'
$run = Start-OpsDiscoveryRun -App $App -Platform 'SCCM' -Params $cm.Params -OutPath $out
$deadline = (Get-Date).AddSeconds(180)
$lines = New-Object System.Collections.Generic.List[string]
while (-not (Test-OpsDiscoveryRunDone -Run $run) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300; foreach ($l in @(Receive-OpsDiscoveryRun -Run $run)) { $lines.Add($l) } }
Check 'run finished in time' (Test-OpsDiscoveryRunDone -Run $run)
if (-not (Test-OpsDiscoveryRunDone -Run $run)) { Stop-OpsDiscoveryRun -Run $run; Start-Sleep 5 }
$result = Complete-OpsDiscoveryRun -Run $run
Write-Host "        result: $result"
foreach ($l in @($lines + @($run.Tail)) | Select-Object -First 12) { Write-Host "        | $l" }
$info = Read-OpsJson -Path (Join-Path $out 'run.json')
Check 'run.json written with a result' ($info -and $info.Result -ne 'Running' -and $info.FinishedUtc)
Check 'run.log written' ((Test-Path (Join-Path $out 'run.log')) -and (Get-Content (Join-Path $out 'run.log') -Raw) -match 'Discover-SCCM')
Check 'run failure reported (no CM console here)' ($result -like 'Failed*' -or $result -like '*errors*') $result
Check 'run listed' (@(Get-OpsRunFolders -App $App -Platform 'SCCM').Count -eq 1)
Set-Content -Path (Join-Path $out 'Sites.csv') -Value '"Name","Description"', '"HQ","main"' -Encoding UTF8

# ---- the screens, built without a window (catches errors in the UI code) ----
Write-Host 'Screens (headless)'
foreach ($m in 'Lite\UI_OpsArea', 'Lite\UI_OpsTasks', 'Lite\UI_OpsQuestions', 'Lite\UI_OpsDiscovery', 'Lite\UI_OpsGlossary', 'Lite\UI_Tab_Data', 'Base\UI_Tab_Overview') {
    $text = [System.IO.File]::ReadAllText((Join-Path $src "Modules\$m.psm1"))
    New-Module -Name (Split-Path $m -Leaf) -ScriptBlock ([scriptblock]::Create($text)) | Import-Module -Global -Force
}
$global:OpsTestErrors.Clear()
$global:OpsViews = $null
$pages = @{}
foreach ($code in 'AD', 'CM', 'CTX', 'VC', 'GEN') {
    $tp = New-Object System.Windows.Forms.TabPage $code
    try { New-OpsAreaTab -Page $tp -App $App -Code $code; $pages[$code] = $tp }
    catch { Check "build $code tab" $false "$($_.Exception.Message) | $($_.InvocationInfo.PositionMessage) | $($_.ScriptStackTrace)" }
}
$tp = New-Object System.Windows.Forms.TabPage 'Start'
try { New-OverviewTab -Page $tp -App $App } catch { Check 'build Start here' $false "$($_.Exception.Message) | $($_.ScriptStackTrace)" }
$tp = New-Object System.Windows.Forms.TabPage 'Data'
try { New-OpsDataTab -Page $tp -App $App } catch { Check 'build Data tab' $false "$($_.Exception.Message) | $($_.ScriptStackTrace)" }
Check 'views registered' (@($global:OpsViews).Count -ge 15) "$(@($global:OpsViews).Count)"
$i = 0
foreach ($v in @($global:OpsViews)) {
    $i++
    try { if ($v.Reload) { & $v.Reload } } catch { Check "reload view $i" $false "$($_.Exception.Message) | $($_.InvocationInfo.PositionMessage) | $($_.ScriptStackTrace)" }
}
foreach ($v in @($global:OpsViews | Where-Object { $_.Grid -and $_.Grid.Rows.Count })) {
    try { $v.Grid.ClearSelection(); $v.Grid.Rows[[Math]::Min(3, $v.Grid.Rows.Count - 1)].Selected = $true }
    catch { $er = $_.Exception.InnerException.ErrorRecord; Check 'select a row' $false "$($_.Exception.Message) | $(if ($er) { $er.InvocationInfo.PositionMessage + ' | ' + $er.ScriptStackTrace })" }
}
$adTasks = @($global:OpsViews | Where-Object { $_.Code -eq 'AD' -and $_.ContainsKey('BtnToday') })[0]
Check 'AD tasks listed (40)' ($adTasks -and $adTasks.Grid.Rows.Count -eq 40) "$(if ($adTasks) { $adTasks.Grid.Rows.Count })"
$adQ = @($global:OpsViews | Where-Object { $_.Code -eq 'AD' -and $_.ContainsKey('Pick') })[0]
Check 'AD questions listed (20)' ($adQ -and $adQ.Grid.Rows.Count -eq 20)
$adD = @($global:OpsViews | Where-Object { $_.Code -eq 'AD' -and $_.ContainsKey('Boxes') })[0]
Check 'AD report rendered in the reader' ($adD -and $adD.Reader.Text -match 'Domain controllers')
Check 'readiness line filled' ($adD -and $adD.Ready.Text.Length -gt 5) "$(if ($adD) { $adD.Ready.Text })"
$esc = ConvertTo-OpsRtfText "a $([char]0x2192) b"
Check 'RTF escapes non-ASCII' ($esc -eq ('a ' + [char]92 + 'u8594? b')) "got [$esc]"
if ($adTasks) {
    try { $adTasks.Loading = $false; Show-OpsTaskDetail -State $adTasks }
    catch { Check 'task detail (direct call)' $false "$($_.Exception.Message) | $($_.InvocationInfo.PositionMessage) | $($_.ScriptStackTrace)" }
}
if ($adTasks) { Write-Host "        detail text: [$($adTasks.Reader.Text)]"; Write-Host "        current: $($adTasks.Current.ID) rows selected: $($adTasks.Grid.SelectedRows.Count)"; $rt = [string]$adTasks.Reader.Rtf; Write-Host "        rtf: $($rt.Substring(0, [Math]::Min(1500, $rt.Length)))" }
Check 'task detail rendered' ($adTasks -and $adTasks.Reader.Text -match 'Why it matters') "$(if ($adTasks) { $adTasks.Reader.Text.Length })"
if ($adQ) { try { Show-OpsQuestionDetail -State $adQ } catch { Check 'question detail (direct call)' $false "$($_.Exception.Message) | $($_.ScriptStackTrace)" } }
Check 'question detail rendered' ($adQ -and $adQ.Reader.Text -match 'Why it matters') "$(if ($adQ) { $adQ.Reader.Text.Length })"
$rb = New-Object System.Windows.Forms.RichTextBox
$rr = New-OpsRtf; $rr.P('Trusts: between the forest and the DCs, see GPO and krbtgt - end-marker'); $rr.Muted('second line with SCCM MP end-two')
$rb.Rtf = $rr.Text()
Check 'underlined terms do not cut the text' ($rb.Text -match 'end-marker' -and $rb.Text -match 'end-two') "got [$($rb.Text)]"
Check 'no errors logged by the screens' ($global:OpsTestErrors.Count -eq 0) (($global:OpsTestErrors | Select-Object -First 3) -join ' || ')

# ---- packs ----
Write-Host 'Packs'
$pack = Join-Path $WorkDir 'test.opspack'
$m = Export-OpsPack -App $App -Path $pack -Passphrase 'correct horse 1' -Include 'Training', 'Discovery'
Check 'pack written' ((Test-Path $pack) -and $m.Files -ge 4) "files=$($m.Files)"
$raw = [System.IO.File]::ReadAllBytes($pack)
Check 'pack starts with OPSPACK1' ([System.Text.Encoding]::ASCII.GetString($raw, 0, 8) -eq 'OPSPACK1')
Check 'pack holds no clear text' (-not ([System.Text.Encoding]::UTF8.GetString($raw) -match 'corp\.example\.test|two tiers'))
$wrong = $false; try { [void](Read-OpsPack -Path $pack -Passphrase 'wrong passphrase') } catch { $wrong = $_.Exception.Message -like '*Wrong passphrase*' }
Check 'wrong passphrase refused' $wrong
$raw[100] = $raw[100] -bxor 1; $bad = Join-Path $WorkDir 'bad.opspack'; [System.IO.File]::WriteAllBytes($bad, $raw)
$tamper = $false; try { [void](Read-OpsPack -Path $bad -Passphrase 'correct horse 1') } catch { $tamper = $true }
Check 'tampered pack refused' $tamper

$B = New-TestApp (Join-Path $WorkDir 'B') @{ Domain = 'corp.example.test' }
Save-OpsProgressItem -App $B -Id 'AD-02' -Status 'Done' -LastDone '2026-02-02' -Notes 'newer here'   # newer than A's AD-02
$pk = Read-OpsPack -Path $pack -Passphrase 'correct horse 1'
$plan = Get-OpsPackPlan -App $B -Pack $pk
Check 'plan: new runs (2 AD + 1 SCCM)' (@($plan.RunsNew).Count -eq 3) "$(@($plan.RunsNew).Count)"
Write-Host (Format-OpsPackPlan -Pack $pk -Plan $plan)
$msg = Import-OpsPack -App $B -Path $pack -Passphrase 'correct horse 1'
Write-Host "        $msg"
$pb = Get-OpsProgress -App $B
Check 'import: GEN-01 taken' ($pb['GEN-01'].Status -eq 'Done')
Check 'import: newer local AD-02 kept' ($pb['AD-02'].Notes -eq 'newer here')
Check 'import: answer taken' ((Get-OpsAnswers -App $B)['Q-AD-01'].Answer -eq 'Yes - two tiers')
Check 'import: run copied' (@(Get-OpsRunFolders -App $B -Platform 'SCCM').Count -eq 1)
$again = Import-OpsPack -App $B -Path $pack -Passphrase 'correct horse 1'
Check 'import again: no runs copied' ($again -match ' 0 discovery run')

$m2 = Export-OpsPack -App $App -Path (Join-Path $WorkDir 'one.opspack') -Passphrase 'correct horse 1' -Include 'Training' -EnvKey 'other.example.test'
Check 'one-domain pack leaves other domains out (only MyTasks.json)' ($m2.Files -eq 1) "files=$($m2.Files)"

Write-Host ''
if ($script:fail) { Write-Host "$($script:fail) check(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed' -ForegroundColor Green
