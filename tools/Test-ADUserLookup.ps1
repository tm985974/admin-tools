<#
.SYNOPSIS
  Tests AD User Lookup's offboarding "Paste list" matching without AD.
.DESCRIPTION
  Runs in Windows PowerShell 5.1 (the CI "ADUserLookup check" workflow) against a
  made-up user list (example.test names).

  powershell -ExecutionPolicy Bypass -File tools\Test-ADUserLookup.ps1
#>
$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot '..\projects\ADUserLookup\Source'
$script:fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Host "  ok    $Name" }
    else { $script:fail++; Write-Host "  FAIL  $Name $Detail" -ForegroundColor Red; if ($env:GITHUB_ACTIONS) { Write-Host "::error::$Name $Detail" } }
}
$text = [IO.File]::ReadAllText((Join-Path $src 'Modules\Admin\ADUserActions_Offboard_TargetList.psm1'))
New-Module -Name OffboardTargetList -ScriptBlock ([scriptblock]::Create($text)) | Import-Module -Global -Force

function U($sam, $disp, $given, $sur, $upn, $mail) { [pscustomobject]@{ SamAccountName = $sam; DisplayName = $disp; GivenName = $given; Surname = $sur; UserPrincipalName = $upn; EmailAddress = $mail; Enabled = $true } }
$users = @(
    (U 'jdoe' 'John Doe' 'John' 'Doe' 'jdoe@corp.example.test' 'john.doe@example.test'),
    (U 'asmith' 'Smith, Anna' 'Anna' 'Smith' 'asmith@corp.example.test' 'anna.smith@example.test'),
    (U 'bjones' 'Bob Jones' 'Bob' 'Jones' 'bjones@corp.example.test' ''),
    (U 'bjones2' 'Bob Jones' 'Bob' 'Jones' 'bjones2@corp.example.test' ''),
    (U 'svc-backup' 'Backup Service' '' '' '' '')
)
$paste = @"
jdoe
CORP\asmith
john.doe@example.test
Doe, John
Anna Smith
Bob Jones
nobody
svc-backup; JDOE
asmith, bjones2, jdoe@corp.example.test
"@
$r = @(Resolve-OffboardPastedNames -Text $paste -Users $users)
function Res($in) { @($r | Where-Object { $_.Input -eq $in })[0] }
Write-Host 'Paste list matching'
Check 'account name' ((Res 'jdoe').Accounts -join ',' -eq 'jdoe' -and (Res 'jdoe').Status -eq 'Found')
Check 'DOMAIN\account' ((Res 'CORP\asmith').Accounts -join ',' -eq 'asmith')
Check 'e-mail address' ((Res 'john.doe@example.test').Accounts -join ',' -eq 'jdoe')
Check 'UPN' ((Res 'jdoe@corp.example.test').Accounts -join ',' -eq 'jdoe')
Check '"Last, First" kept as one name' ((Res 'Doe, John').Accounts -join ',' -eq 'jdoe')
Check '"First Last" when the display name is "Last, First"' ((Res 'Anna Smith').Accounts -join ',' -eq 'asmith')
Check 'two accounts with one name -> several matches' ((Res 'Bob Jones').Status -eq 'Several matches' -and @((Res 'Bob Jones').Accounts).Count -eq 2)
Check 'not found' ((Res 'nobody').Status -eq 'Not found' -and -not @((Res 'nobody').Accounts).Count)
Check '; separated, any case' ((Res 'svc-backup').Status -eq 'Found' -and (Res 'JDOE').Accounts -join ',' -eq 'jdoe')
Check 'comma list split' ((Res 'asmith').Status -eq 'Found' -and (Res 'bjones2').Status -eq 'Found')
Check 'entry count' ($r.Count -eq 12) "got $($r.Count): $(($r | ForEach-Object { $_.Input }) -join ' | ')"

# ---------------- protected from accidental deletion ----------------
Write-Host 'Protected from accidental deletion'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$text = [IO.File]::ReadAllText((Join-Path $src 'Modules\Admin\Services_AD_Reporting.psm1'))
New-Module -Name ADReporting -ScriptBlock ([scriptblock]::Create($text)) | Import-Module -Global -Force
$global:Prot = @{ 'jdoe' = $true; 'asmith' = $false; 'bjones' = $true }
function global:Get-ADUser { param($Identity, $Properties, $Server, $ErrorAction) if (-not $global:Prot.ContainsKey($Identity)) { throw 'not found' }; [pscustomobject]@{ SamAccountName = $Identity; DistinguishedName = "CN=$Identity,OU=Staff,DC=corp,DC=example,DC=test"; ProtectedFromAccidentalDeletion = $global:Prot[$Identity] } }
$global:SetCalls = New-Object System.Collections.ArrayList
function global:Set-ADObject { param($Identity, $ProtectedFromAccidentalDeletion, $Server, $ErrorAction) if ($Identity -like 'CN=bjones,*') { throw 'Access is denied' }; [void]$global:SetCalls.Add("$Identity=$ProtectedFromAccidentalDeletion") }
function global:Write-OperationLog { param($Context, $Action, $Target, $Result, $Detail) }
$global:Answer = $true; $global:Shown = ''
function global:Confirm-AppCommand { param($App, $Title, $Code, $Summary, $RunLabel, $Kind, [switch]$Always) $global:Shown = $Code; return $global:Answer }

$p = @(Get-ADProtectedObjects -Identity @('jdoe', 'asmith', 'bjones', 'ghost') -Type User)
Check 'protected ones found (not found ignored)' ((($p | ForEach-Object { $_.Identity }) -join ',') -eq 'jdoe,bjones')
$r = Invoke-ADUnprotectPrompt -Identity @('jdoe', 'asmith', 'bjones') -Type User -Action Move
Check 'Yes: protection cleared, a failed clear is skipped' ($r.Cleared['jdoe'] -and -not $r.Cleared['bjones'] -and $r.Skip['bjones'] -and -not $r.Skip['asmith'] -and -not $r.Skip['jdoe'])
Check 'command window shows Set-ADObject ... $false' ($global:Shown.Contains("Set-ADObject -Identity 'CN=jdoe,OU=Staff,DC=corp,DC=example,DC=test' -ProtectedFromAccidentalDeletion `$false") -and $global:Shown.Contains('ticked again'))
$global:Answer = $false; $global:SetCalls.Clear()
$r = Invoke-ADUnprotectPrompt -Identity @('jdoe', 'asmith') -Type User -Action Delete
Check 'Cancel: protected ones skipped, nothing changed' ($r.Skip['jdoe'] -and -not $r.Skip['asmith'] -and -not $r.Cleared.Count -and -not $global:SetCalls.Count)
$global:Shown = ''
$r = Invoke-ADUnprotectPrompt -Identity @('asmith') -Type User -Action Delete
Check 'nothing protected: no question asked' (-not $global:Shown -and -not $r.Skip.Count)

Write-Host ''
if ($script:fail) { Write-Host "$script:fail check(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.'
exit 0
