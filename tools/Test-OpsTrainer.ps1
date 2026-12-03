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
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Host "  ok    $Name" }
    else { $script:fail++; Write-Host "  FAIL  $Name $Detail" -ForegroundColor Red; if ($env:GITHUB_ACTIONS) { Write-Host "::error::$Name $Detail" } }
}

foreach ($m in 'Base\Services_Environment', 'Base\Services_Commands', 'Base\Services_Filter', 'Lite\Services_OpsData', 'Lite\Services_OpsScripts', 'Lite\Services_OpsDiscovery', 'Lite\Services_OpsPack') {
    $text = [System.IO.File]::ReadAllText((Join-Path $src "Modules\$m.psm1"))
    New-Module -Name (Split-Path $m -Leaf) -ScriptBlock ([scriptblock]::Create($text)) | Import-Module -Global -Force
}

function New-TestApp([string]$Root, [hashtable]$Settings) {
    if (Test-Path $Root) { Remove-Item $Root -Recurse -Force }
    $cfg = Join-Path $Root 'Config'
    [void](New-Item -ItemType Directory -Path $cfg -Force)
    Copy-Item (Join-Path $src 'Config\*.json') $cfg
    $a = [pscustomobject]@{ LocalAppData = $Root; DataRoot = $Root; Version = '1.0.0'; Tier = 'User'; CanEditDefaults = $false; PortableData = $true; ActiveName = 'Default'; Settings = $Settings }
    $a | Add-Member -MemberType ScriptMethod -Name GetSetting -Value { param($k) if ($this.Settings.ContainsKey($k)) { [string]$this.Settings[$k] } else { '' } }
    $a | Add-Member -MemberType ScriptMethod -Name Log -Value { param($l, $s, $t) Write-Host "        [$l] $s $t" }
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
Check 'questions loaded (25)' (@(Get-OpsQuestions -App $App).Count -eq 25)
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
Check 'plan: new run' (@($plan.RunsNew).Count -eq 1)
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
