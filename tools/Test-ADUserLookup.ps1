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
Check 'entry count' ($r.Count -eq 13) "got $($r.Count): $(($r | ForEach-Object { $_.Input }) -join ' | ')"

Write-Host ''
if ($script:fail) { Write-Host "$script:fail check(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.'
exit 0
