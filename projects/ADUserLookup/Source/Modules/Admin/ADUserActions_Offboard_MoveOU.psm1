#region -- ADUserActions.Offboard.MoveOU.psm1 ---------------------------------
# Concern : Step 3 of the offboarding workflow - moves the target account to
#           the configured Disabled Accounts OU.
# Load order: 40 - depends on ADUserActions.Banner (script scope, UA-Log),
#                            Services.AD.Reporting (Write-OperationLog)
# Split from: ADUserActions.psm1
#endregion

#region -- Invoke-OffboardMoveOU ----------------------------------------------
function Invoke-OffboardMoveOU {
    <#
    .SYNOPSIS
        Moves the AD account to the target Disabled OU. Returns $true on success.
    #>
    # -Reprotect: the protection was unticked just before (Invoke-ADUnprotectPrompt) -
    # tick it again on the moved object.
    param([string]$Sam, [string]$TargetOU, [PSCustomObject]$Context, [hashtable]$SrvParam, [switch]$Reprotect)
    try {
        $uObj = Get-ADUser -Identity $Sam @SrvParam -ErrorAction Stop
        $moved = Move-ADObject -Identity $uObj.DistinguishedName -TargetPath $TargetOU @SrvParam -PassThru -ErrorAction Stop
        Write-OperationLog -Context $Context -Action 'OFFBOARD-MOVE' -Target $Sam `
            -Result 'OK' -Detail "TargetOU=$TargetOU"
        UA-Log "  [3/5] Moved to $TargetOU" 'ok'
        if ($Reprotect) {
            try {
                $newDn = if ($moved) { [string]$moved.DistinguishedName } else { [string](Get-ADUser -Identity $Sam @SrvParam -ErrorAction Stop).DistinguishedName }
                Set-ADObject -Identity $newDn -ProtectedFromAccidentalDeletion $true @SrvParam -ErrorAction Stop
                UA-Log '        protection from accidental deletion ticked again' 'ok'
            } catch { UA-Log "        could not tick the protection again: $($_.Exception.Message)" 'warn' }
        }
        return $true
    } catch {
        Write-OperationLog -Context $Context -Action 'OFFBOARD-MOVE' -Target $Sam `
            -Result 'FAIL' -Detail $_.Exception.Message
        UA-Log "  [3/5] Move failed: $($_.Exception.Message)" 'err'
        return $false
    }
}
#endregion

Export-ModuleMember -Function Invoke-OffboardMoveOU
