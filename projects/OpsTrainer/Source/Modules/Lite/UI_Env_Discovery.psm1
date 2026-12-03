# UI_Env_Discovery.psm1   (LITE TIER)
#
# "Discovery" page on the Environment tab: what the discovery scripts need for
# this domain. Saved with the tab's Save button (the page never saves itself).
# Blank AD domains = the environment's Domain (or the current domain); blank
# Delivery Controller = this computer.

function Register-OpsEnvironmentPage {
    Register-EnvironmentSection -Title 'Discovery' -Order 10 -Build {
        param($Page, $App)
        $boxes = [ordered]@{}
        $y = 12
        $note = New-Object System.Windows.Forms.Label
        $note.Location = New-Object System.Drawing.Point(12, $y); $note.Size = New-Object System.Drawing.Size(860, 34); $note.ForeColor = $App.Theme.Muted
        $note.Text = 'One environment = one domain. Lists take commas or spaces. These are only read by the discovery scripts (read-only); nothing here is ever changed on the systems.'
        $Page.Controls.Add($note); $y += 42
        $fields = @(
            @{ Key = 'OpsAdDomains';       Caption = 'AD domains to inventory';         Width = 420; Hint = 'blank = the Domain field, else the current domain' },
            @{ Key = 'OpsStaleDays';       Caption = 'Stale account age (days)';        Width = 60;  Hint = 'default 90' },
            @{ Key = 'OpsCmSiteCode';      Caption = 'SCCM site code';                  Width = 60;  Hint = 'e.g. P01' },
            @{ Key = 'OpsCmSiteServer';    Caption = 'SCCM site server';                Width = 300; Hint = 'needs the CM console on this computer' },
            @{ Key = 'OpsCtxAdminAddress'; Caption = 'Citrix Delivery Controller';      Width = 300; Hint = 'blank = this computer; needs the Citrix SDK' },
            @{ Key = 'OpsVcServers';       Caption = 'vCenter server(s)';               Width = 420; Hint = 'needs PowerCLI; the account is asked at each run' },
            @{ Key = 'OpsVcSnapshotDays';  Caption = 'Snapshot age to flag (days)';     Width = 60;  Hint = 'default 3' })
        foreach ($f in $fields) {
            $l = New-Object System.Windows.Forms.Label
            $l.Text = $f.Caption + ':'; $l.Location = New-Object System.Drawing.Point(12, ($y + 3)); $l.AutoSize = $true
            $t = New-Object System.Windows.Forms.TextBox
            $t.Location = New-Object System.Drawing.Point(230, $y); $t.Width = $f.Width
            $h = New-Object System.Windows.Forms.Label
            $h.Text = $f.Hint; $h.AutoSize = $true; $h.ForeColor = $App.Theme.Muted
            $h.Location = New-Object System.Drawing.Point((240 + $f.Width), ($y + 3))
            $Page.Controls.AddRange(@($l, $t, $h))
            $boxes[$f.Key] = $t
            $y += 30
        }
        $chkSf = New-Object System.Windows.Forms.CheckBox
        $chkSf.Text = 'Citrix: StoreFront only (when run on a StoreFront server)'
        $chkSf.Location = New-Object System.Drawing.Point(230, $y); $chkSf.AutoSize = $true
        $Page.Controls.Add($chkSf)
        @{
            Load = {
                param($Record)
                foreach ($k in @($boxes.Keys)) { $boxes[$k].Text = $(if ($Record -and $Record.Contains($k) -and $null -ne $Record[$k]) { [string]$Record[$k] } else { '' }) }
                $v = $(if ($Record -and $Record.Contains('OpsCtxStoreFrontOnly')) { [string]$Record['OpsCtxStoreFrontOnly'] } else { '' })
                $chkSf.Checked = ($v -eq 'True')
            }.GetNewClosure()
            Collect = {
                param($Record)
                $h = [ordered]@{}
                foreach ($k in @($boxes.Keys)) { $h[$k] = $boxes[$k].Text.Trim() }
                foreach ($k in 'OpsStaleDays', 'OpsVcSnapshotDays') { $n = 0; if ([int]::TryParse($h[$k], [ref]$n)) { $h[$k] = $n } }
                $h['OpsCmSiteCode'] = ([string]$h['OpsCmSiteCode']).ToUpper()
                $h['OpsCtxStoreFrontOnly'] = [bool]$chkSf.Checked
                return $h
            }.GetNewClosure()
            Validate = {
                param($Record)
                foreach ($k in 'OpsStaleDays', 'OpsVcSnapshotDays') {
                    $t = $boxes[$k].Text.Trim(); $n = 0
                    if ($t -and (-not [int]::TryParse($t, [ref]$n) -or $n -lt 1 -or $n -gt 3650)) { return 'Day counts are whole numbers from 1 to 3650.' }
                }
                $sc = $boxes['OpsCmSiteCode'].Text.Trim()
                if ($sc -and $sc -notmatch '^[A-Za-z0-9]{3}$') { return 'The SCCM site code is three letters / digits (for example P01).' }
                return ''
            }.GetNewClosure()
        }
    }
}
